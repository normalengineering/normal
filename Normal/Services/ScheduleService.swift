import DeviceActivity
import FamilyControls
import Foundation
import Observation
import SwiftData

@MainActor
@Observable
final class ScheduleService {
    private let activityCenter: any DeviceActivityProviding
    private let sharedStore: any SharedStoreProviding
    private let clock: () -> Date

    init(
        activityCenter: any DeviceActivityProviding = DeviceActivityCenter(),
        sharedStore: any SharedStoreProviding = SharedStore(),
        clock: @escaping () -> Date = { .now }
    ) {
        self.activityCenter = activityCenter
        self.sharedStore = sharedStore
        self.clock = clock
    }

    func sync(_ schedule: BlockSchedule) throws {
        let activityName = activityName(for: schedule)
        activityCenter.stopMonitoring([activityName])

        guard schedule.isEnabled else {
            CallbackLog.record("app sync \"\(schedule.name)\": stopped (disabled)")
            return
        }

        let deviceSchedule = makeDeviceSchedule(for: schedule)
        do {
            try activityCenter.startMonitoring(activityName, during: deviceSchedule, events: [:])
        } catch DeviceActivityCenter.MonitoringError.excessiveActivities {
            CallbackLog.record("app sync \"\(schedule.name)\": too many activities")
            throw ScheduleRegistrationError.tooManyActivities
        } catch {
            CallbackLog.record("app sync \"\(schedule.name)\": startMonitoring failed: \(error)")
            throw error
        }
        CallbackLog.record("app sync \"\(schedule.name)\": stopped + restarted")
    }

    @discardableResult
    func registerAll(
        _ schedules: [BlockSchedule],
        screenTimeService: any ScreenTimeProviding
    ) -> Bool {
        do {
            try commit(screenTimeService) { _ in
                syncAllToSharedStore(schedules)
            }
        } catch {
            return false
        }
        let wanted = Set(schedules.filter(\.isEnabled).map { activityName(for: $0).rawValue })
        let stale = activityCenter.monitoredActivityNames.filter { $0.hasPrefix("schedule_") && !wanted.contains($0) }
        if !stale.isEmpty {
            activityCenter.stopMonitoring(stale.map { DeviceActivityName($0) })
        }
        activityCenter.syncHeartbeat(sharedStore: sharedStore, at: clock())
        for schedule in schedules where schedule.isEnabled && !isRegistered(schedule) {
            try? sync(schedule)
        }
        return true
    }

    private func isRegistered(_ schedule: BlockSchedule) -> Bool {
        activityCenter.registeredSchedule(for: activityName(for: schedule))?
            .hasSameWindow(as: makeDeviceSchedule(for: schedule)) == true
    }

    func mirrorCustomDomainsEnabled(_ enabled: Bool) {
        sharedStore.setCustomDomainsEnabled(enabled)
    }

    func remove(
        _ schedule: BlockSchedule,
        remaining: [BlockSchedule],
        screenTimeService: any ScreenTimeProviding
    ) throws {
        let activity = activityName(for: schedule)
        let now = try commitEdit(screenTimeService) { now in
            let monitored = activityCenter.monitoredActivityNames
            if let previous = sharedStore.loadSchedules().first(where: { $0.id == schedule.id }),
                !previous.isTimed,
                previous.isEffectivelyEnabled(monitoredActivities: monitored)
            {
                guard screenTimeService.preserveSchedule(previous, at: now) else {
                    throw ScheduleRegistrationError.storageUnavailable
                }
            }
            if let context = schedule.modelContext {
                if context.hasChanges { try save(context) }
                let writer = ModelContext(context.container)
                writer.delete(writer.model(for: schedule.persistentModelID))
                try save(writer)
            }
            syncAllToSharedStore(remaining)
        }
        activityCenter.stopMonitoring([activity])
        activityCenter.syncHeartbeat(sharedStore: sharedStore, at: now)
    }

    func update(
        _ schedule: BlockSchedule,
        allSchedules: [BlockSchedule],
        screenTimeService: any ScreenTimeProviding,
        edit: (BlockSchedule) -> Void
    ) throws {
        let snapshot = BlockSchedule.Snapshot(schedule)
        edit(schedule)
        do {
            try syncAndPersist(
                schedule,
                allSchedules: allSchedules,
                screenTimeService: screenTimeService
            )
        } catch ScheduleRegistrationError.storageUnavailable {
            let saved = schedule.modelContext?.hasChanges == false
            snapshot.restore(to: schedule)
            if saved { try save(schedule.modelContext) }
            throw ScheduleRegistrationError.storageUnavailable
        }
    }

    func toggleEnabled(
        _ schedule: BlockSchedule,
        allSchedules: [BlockSchedule],
        screenTimeService: any ScreenTimeProviding
    ) throws {
        try update(schedule, allSchedules: allSchedules, screenTimeService: screenTimeService) {
            $0.isEnabled.toggle()
        }
    }

    @discardableResult
    func disableAll(
        _ schedules: [BlockSchedule],
        screenTimeService: any ScreenTimeProviding
    ) -> Bool {
        do {
            try commit(screenTimeService) { _ in
                try disableAllStored(schedules)
            }
        } catch {
            return false
        }
        stopAllMonitoring(schedules)
        return true
    }

    func disableAllStored(_ schedules: [BlockSchedule]) throws {
        let enabled = schedules.filter(\.isEnabled)
        for schedule in enabled {
            schedule.isEnabled = false
        }
        try save(enabled.first?.modelContext) {
            for schedule in enabled {
                schedule.isEnabled = true
            }
        }
        syncAllToSharedStore(schedules)
    }

    func stopAllMonitoring(_ schedules: [BlockSchedule]) {
        for schedule in schedules {
            try? sync(schedule)
        }
        activityCenter.syncHeartbeat(sharedStore: sharedStore, at: clock())
    }

    func syncAllToSharedStore(_ schedules: [BlockSchedule], activating activated: ScheduleDTO? = nil) {
        var previous: [UUID: ScheduleDTO] = [:]
        for dto in sharedStore.loadSchedules() {
            previous[dto.id] = dto
        }
        sharedStore.saveSchedules(
            schedules.compactMap { schedule in
                if let activated, activated.id == schedule.id { return activated }
                let stored = previous[schedule.id]
                return schedule.toDTO(activatedAt: stored?.activatedAt, startsAfter: stored?.startsAfter)
            })
    }

    func syncAndPersist(
        _ schedule: BlockSchedule,
        allSchedules: [BlockSchedule],
        screenTimeService: any ScreenTimeProviding
    ) throws {
        let now = try commitEdit(screenTimeService) { now in
            try save(schedule.modelContext)
            let previous = sharedStore.loadSchedules().first { $0.id == schedule.id }
            let wasEnabled = previous?.isEffectivelyEnabled(monitoredActivities: activityCenter.monitoredActivityNames) == true
            let rulesChanged = previous.map { !schedule.hasSameRules(as: $0) } ?? true
            let activates = schedule.isEnabled && (!wasEnabled || rulesChanged)
            let preserves =
                if let previous,
                    wasEnabled,
                    !schedule.isEnabled || rulesChanged,
                    keepsAppliedState(of: previous, after: schedule, at: now)
                {
                    true
                } else {
                    false
                }
            if preserves, let previous, let kept = preservedDTO(for: previous, after: schedule),
                !screenTimeService.preserveSchedule(kept, at: now)
            {
                throw ScheduleRegistrationError.storageUnavailable
            }
            let waitsForNextStart = !schedule.isTimed && wasEnabled
            let activated = activates ? schedule.toDTO(activatedAt: now, startsAfter: waitsForNextStart ? now : nil) : nil
            syncAllToSharedStore(allSchedules, activating: activated)
        }
        activityCenter.syncHeartbeat(sharedStore: sharedStore, at: now)
        try sync(schedule)
    }

    private func save(_ context: ModelContext?, onFailure: () -> Void = {}) throws {
        do {
            try context?.save()
        } catch {
            onFailure()
            throw ScheduleRegistrationError.storageUnavailable
        }
    }

    private func commitEdit(
        _ screenTimeService: any ScreenTimeProviding,
        changes: (Date) throws -> Void
    ) throws -> Date {
        try commit(screenTimeService) { now in
            guard screenTimeService.reconcile(at: now) else { throw ScheduleRegistrationError.storageUnavailable }
            try changes(now)
        }
    }

    @discardableResult
    private func commit(
        _ screenTimeService: any ScreenTimeProviding,
        changes: (Date) throws -> Void
    ) throws -> Date {
        let applied = try SharedFileLock.withLock(at: sharedStore.lockURL) {
            let now = clock()
            try changes(now)
            guard screenTimeService.reconcile(at: now) else { throw ScheduleRegistrationError.storageUnavailable }
            return now
        }
        guard let applied else { throw ScheduleRegistrationError.storageUnavailable }
        return applied
    }

    private func preservedDTO(for previous: ScheduleDTO, after schedule: BlockSchedule) -> ScheduleDTO? {
        guard previous.isTimed else { return previous }
        guard let previousSelection = try? FamilyActivitySelection.fromData(previous.selectionData) else {
            return nil
        }
        let keptSelection = previousSelection.intersection(schedule.selection)
        let scheduleDomains = Set(schedule.customDomains.compactMap(DomainNormalizer.normalize))
        let keptDomains = previous.customDomains.filter {
            guard let normalized = DomainNormalizer.normalize($0) else { return false }
            return scheduleDomains.contains(normalized)
        }
        guard !keptSelection.isEmpty || !keptDomains.isEmpty,
            let data = try? keptSelection.toData()
        else { return nil }
        return ScheduleDTO(
            id: previous.id,
            name: previous.name,
            selectionData: data,
            startHour: previous.startHour,
            startMinute: previous.startMinute,
            durationMinutes: previous.durationMinutes,
            weekdays: previous.weekdays,
            shouldBlock: previous.shouldBlock,
            isTimed: previous.isTimed,
            customDomains: keptDomains,
            isEnabled: previous.isEnabled,
            activatedAt: previous.activatedAt
        )
    }

    private func keepsAppliedState(of previous: ScheduleDTO, after schedule: BlockSchedule, at now: Date) -> Bool {
        if previous.isTimed {
            return schedule.isEnabled && !schedule.isTimed && schedule.shouldBlock == previous.shouldBlock
        }
        let windowEndsUnblock = schedule.isTimed && !schedule.shouldBlock && schedule.isActive(at: now)
        return previous.shouldBlock || !windowEndsUnblock
    }

    private func activityName(for schedule: BlockSchedule) -> DeviceActivityName {
        DeviceActivityName(SharedConstants.scheduleActivityName(for: schedule.id))
    }

    private func makeDeviceSchedule(for schedule: BlockSchedule) -> DeviceActivitySchedule {
        var start = DateComponents()
        start.hour = schedule.startHour
        start.minute = schedule.startMinute
        start.second = 0

        let startSeconds = (schedule.startHour * 60 + schedule.startMinute) * 60
        let durationSeconds = min(schedule.effectiveDurationMinutes * 60, 86400 - 1)
        let endSeconds = (startSeconds + durationSeconds) % 86400
        var end = DateComponents()
        end.hour = endSeconds / 3600
        end.minute = endSeconds % 3600 / 60
        end.second = endSeconds % 60

        return DeviceActivitySchedule(intervalStart: start, intervalEnd: end, repeats: true)
    }
}

enum ScheduleRegistrationError: LocalizedError, Equatable {
    case tooManyActivities
    case storageUnavailable

    var errorDescription: String? {
        switch self {
        case .tooManyActivities:
            String(
                localized:
                    "Saved, but iOS only tracks 20 schedules and timers at once, so this schedule may start or end up to 30 minutes late. Turn off another schedule to make it exact."
            )
        case .storageUnavailable:
            String(
                localized:
                    "Couldn't update this schedule right now. Try again."
            )
        }
    }
}
