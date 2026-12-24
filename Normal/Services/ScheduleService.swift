import DeviceActivity
import FamilyControls
import Foundation
import Observation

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

    func registerAll(
        _ schedules: [BlockSchedule],
        screenTimeService: any ScreenTimeProviding
    ) {
        syncAllToSharedStore(schedules)
        let wanted = Set(schedules.filter(\.isEnabled).map { activityName(for: $0).rawValue })
        let stale = activityCenter.monitoredActivityNames.filter { $0.hasPrefix("schedule_") && !wanted.contains($0) }
        if !stale.isEmpty {
            activityCenter.stopMonitoring(stale.map { DeviceActivityName($0) })
        }
        activityCenter.syncHeartbeat(sharedStore: sharedStore, at: clock())
        for schedule in schedules where schedule.isEnabled && !isRegistered(schedule) {
            try? sync(schedule)
        }
        screenTimeService.reconcile()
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
        let now = clock()
        let monitored = activityCenter.monitoredActivityNames
        if let previous = sharedStore.loadSchedules().first(where: { $0.id == schedule.id }),
            !previous.isTimed,
            previous.isEffectivelyEnabled(monitoredActivities: monitored)
        {
            guard screenTimeService.preserveSchedule(previous, at: now) else {
                throw ScheduleRegistrationError.storageUnavailable
            }
        }
        activityCenter.stopMonitoring([activityName(for: schedule)])
        syncAllToSharedStore(remaining)
        activityCenter.syncHeartbeat(sharedStore: sharedStore, at: now)
        screenTimeService.reconcile()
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
            snapshot.restore(to: schedule)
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

    func disableAll(
        _ schedules: [BlockSchedule],
        screenTimeService: any ScreenTimeProviding
    ) {
        disableAllStored(schedules)
        stopAllMonitoring(schedules)
        screenTimeService.reconcile()
    }

    func disableAllStored(_ schedules: [BlockSchedule]) {
        for schedule in schedules where schedule.isEnabled {
            schedule.isEnabled = false
        }
        syncAllToSharedStore(schedules)
    }

    func stopAllMonitoring(_ schedules: [BlockSchedule]) {
        for schedule in schedules {
            try? sync(schedule)
        }
        activityCenter.syncHeartbeat(sharedStore: sharedStore, at: clock())
    }

    func syncAllToSharedStore(
        _ schedules: [BlockSchedule],
        activating activatedID: UUID? = nil,
        activatedAt activationDate: Date? = nil
    ) {
        var previous: [UUID: Date] = [:]
        for dto in sharedStore.loadSchedules() {
            previous[dto.id] = dto.activatedAt
        }
        let resolvedActivation = activationDate ?? clock()
        sharedStore.saveSchedules(
            schedules.compactMap { schedule in
                schedule.toDTO(activatedAt: schedule.id == activatedID ? resolvedActivation : previous[schedule.id])
            })
    }

    func syncAndPersist(
        _ schedule: BlockSchedule,
        allSchedules: [BlockSchedule],
        screenTimeService: any ScreenTimeProviding
    ) throws {
        let previous = sharedStore.loadSchedules().first { $0.id == schedule.id }
        let wasEnabled = previous?.isEffectivelyEnabled(monitoredActivities: activityCenter.monitoredActivityNames) == true
        let rulesChanged = previous.map { !schedule.hasSameRules(as: $0) } ?? true
        let activates = schedule.isEnabled && (!wasEnabled || rulesChanged)
        let now = clock()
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
        let scheduleToPreserve: ScheduleDTO? =
            if preserves, let previous {
                preservedDTO(for: previous, after: schedule)
            } else {
                nil
            }
        let clearsPreservedUnblocks =
            activates && schedule.isTimed && !schedule.shouldBlock && schedule.isActive(at: now)
        let removedFromTimedUnblock =
            preserves && previous?.isTimed == true && previous?.shouldBlock == false
        var clearSelection = clearsPreservedUnblocks ? schedule.selection : FamilyActivitySelection()
        var clearDomains = clearsPreservedUnblocks ? schedule.customDomains : []
        if removedFromTimedUnblock, let previous {
            if let previousSelection = try? FamilyActivitySelection.fromData(previous.selectionData) {
                clearSelection = clearSelection.union(previousSelection.subtracting(schedule.selection))
            }
            let keptNormalized = Set(schedule.customDomains.compactMap(DomainNormalizer.normalize))
            clearDomains += previous.customDomains.filter {
                guard let normalized = DomainNormalizer.normalize($0) else { return false }
                return !keptNormalized.contains(normalized)
            }
        }
        if scheduleToPreserve != nil || !clearSelection.isEmpty || !clearDomains.isEmpty {
            guard
                screenTimeService.preserveSchedule(
                    scheduleToPreserve,
                    clearingUnblocksFor: clearSelection,
                    customDomains: clearDomains,
                    at: now
                )
            else {
                throw ScheduleRegistrationError.storageUnavailable
            }
        }
        let activationDate =
            activates
            ? permanentActivationDate(for: schedule, previous: previous, wasEnabled: wasEnabled, now: now)
            : nil
        syncAllToSharedStore(
            allSchedules,
            activating: activates ? schedule.id : nil,
            activatedAt: activationDate
        )
        screenTimeService.reconcile()
        activityCenter.syncHeartbeat(sharedStore: sharedStore, at: now)
        try sync(schedule)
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

    private func permanentActivationDate(
        for schedule: BlockSchedule,
        previous: ScheduleDTO?,
        wasEnabled: Bool,
        now: Date
    ) -> Date {
        guard !schedule.isTimed, wasEnabled, previous?.isTimed == false else { return now }
        return schedule.nextActivation(after: now)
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
