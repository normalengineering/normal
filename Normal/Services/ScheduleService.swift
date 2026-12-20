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
        screenTimeService: any ScreenTimeProviding,
        constrainedTo main: SelectionConstraint? = nil
    ) {
        let now = clock()
        let monitored = activityCenter.monitoredActivityNames
        let previousByID = loadPreviousByID()
        let pending = resolvePendingPermanentSchedules(
            schedules: schedules,
            previousByID: previousByID,
            monitored: monitored,
            constrainedTo: main,
            screenTimeService: screenTimeService,
            at: now
        )
        persistSchedules(
            schedules,
            previousByID: previousByID,
            reactivated: pending.reactivated,
            constrainedTo: main,
            keepingUnchanged: pending.keepingUnchanged,
            appending: pending.retainedOrphans
        )
        let wanted = Set(
            schedules
                .filter { $0.isEnabled || pending.keepingUnchanged[$0.id] != nil }
                .map { activityName(for: $0).rawValue }
                + pending.retainedOrphans.map { SharedConstants.scheduleActivityName(for: $0.id) }
        )
        let stale = activityCenter.monitoredActivityNames.filter { $0.hasPrefix("schedule_") && !wanted.contains($0) }
        if !stale.isEmpty {
            activityCenter.stopMonitoring(stale.map { DeviceActivityName($0) })
        }
        activityCenter.syncHeartbeat(sharedStore: sharedStore, at: now)
        for schedule in schedules
        where schedule.isEnabled && pending.keepingUnchanged[schedule.id] == nil && !isRegistered(schedule) {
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
        screenTimeService: any ScreenTimeProviding,
        constrainedTo main: SelectionConstraint? = nil
    ) throws {
        let now = clock()
        let monitored = activityCenter.monitoredActivityNames
        let previousByID = loadPreviousByID()
        if let previous = previousByID[schedule.id],
            !previous.isTimed,
            previous.isEffectivelyEnabled(monitoredActivities: monitored)
        {
            let toPreserve = preservationDTO(for: schedule, previous: previous, constrainedTo: main)
            guard screenTimeService.preservePermanentSchedule(toPreserve, at: now) else {
                throw ScheduleRegistrationError.storageUnavailable
            }
        }
        let pending = resolvePendingPermanentSchedules(
            schedules: remaining,
            previousByID: previousByID,
            monitored: monitored,
            constrainedTo: main,
            excludingOrphanID: schedule.id,
            screenTimeService: screenTimeService,
            at: now
        )
        let targetActivity = activityName(for: schedule)
        let otherResolvedOrphans = pending.resolvedOrphanActivities.filter { $0 != targetActivity }
        if !otherResolvedOrphans.isEmpty {
            activityCenter.stopMonitoring(otherResolvedOrphans)
        }
        activityCenter.stopMonitoring([targetActivity])
        persistSchedules(
            remaining,
            previousByID: previousByID,
            reactivated: pending.reactivated,
            constrainedTo: main,
            keepingUnchanged: pending.keepingUnchanged,
            appending: pending.retainedOrphans
        )
        for resolved in pending.resolvedSchedules where !resolved.isEnabled || !isRegistered(resolved) {
            try? sync(resolved)
        }
        activityCenter.syncHeartbeat(sharedStore: sharedStore, at: now)
        screenTimeService.reconcile()
    }

    func toggleEnabled(
        _ schedule: BlockSchedule,
        allSchedules: [BlockSchedule],
        screenTimeService: any ScreenTimeProviding,
        constrainedTo main: SelectionConstraint? = nil
    ) throws {
        let wasEnabled = schedule.isEnabled
        schedule.isEnabled.toggle()
        do {
            try syncAndPersist(
                schedule,
                allSchedules: allSchedules,
                screenTimeService: screenTimeService,
                constrainedTo: main
            )
        } catch ScheduleRegistrationError.storageUnavailable {
            schedule.isEnabled = wasEnabled
            throw ScheduleRegistrationError.storageUnavailable
        }
    }

    func disableAll(
        _ schedules: [BlockSchedule],
        screenTimeService: any ScreenTimeProviding
    ) {
        for schedule in schedules where schedule.isEnabled {
            schedule.isEnabled = false
        }
        for schedule in schedules {
            try? sync(schedule)
        }
        let remainingScheduleActivities = activityCenter.monitoredActivityNames.filter { $0.hasPrefix("schedule_") }
        if !remainingScheduleActivities.isEmpty {
            activityCenter.stopMonitoring(remainingScheduleActivities.map { DeviceActivityName($0) })
        }
        let previousByID = loadPreviousByID()
        sharedStore.saveSchedules(
            schedules.compactMap { schedule in
                if let previous = previousByID[schedule.id] {
                    return ScheduleDTO(
                        id: previous.id,
                        name: schedule.name,
                        selectionData: previous.selectionData,
                        startHour: previous.startHour,
                        startMinute: previous.startMinute,
                        durationMinutes: previous.durationMinutes,
                        weekdays: previous.weekdays,
                        shouldBlock: previous.shouldBlock,
                        isTimed: previous.isTimed,
                        customDomains: previous.customDomains,
                        isEnabled: false,
                        activatedAt: previous.activatedAt
                    )
                }
                return schedule.toDTO()
            }
        )
        activityCenter.syncHeartbeat(sharedStore: sharedStore, at: clock())
        screenTimeService.reconcile()
    }

    func syncAllToSharedStore(
        _ schedules: [BlockSchedule],
        constrainedTo main: SelectionConstraint? = nil
    ) {
        let previousByID = loadPreviousByID()
        let pending = resolvePendingPermanentSchedules(
            schedules: schedules,
            previousByID: previousByID,
            monitored: activityCenter.monitoredActivityNames,
            constrainedTo: main,
            screenTimeService: nil,
            at: clock()
        )
        persistSchedules(
            schedules,
            previousByID: previousByID,
            constrainedTo: main,
            keepingUnchanged: pending.keepingUnchanged,
            appending: pending.retainedOrphans
        )
    }

    struct ConstrainedSyncPlan {
        fileprivate let schedules: [BlockSchedule]
        fileprivate let previousByID: [UUID: ScheduleDTO]
        fileprivate let constrainedTo: SelectionConstraint?
        fileprivate let confirmedRemovals: FamilyActivitySelection?
        fileprivate let pending: PendingPermanentResolution
        let now: Date
        let schedulesToPreserve: [ScheduleDTO]
        let hasChanges: Bool
    }

    func prepareConstrainedSync(
        _ schedules: [BlockSchedule],
        constrainedTo main: SelectionConstraint?,
        confirmedRemovals: FamilyActivitySelection? = nil
    ) -> ConstrainedSyncPlan {
        let previousDTOs = sharedStore.loadSchedules()
        let now = clock()
        guard !schedules.isEmpty || !previousDTOs.isEmpty else {
            return ConstrainedSyncPlan(
                schedules: schedules,
                previousByID: [:],
                constrainedTo: main,
                confirmedRemovals: confirmedRemovals,
                pending: PendingPermanentResolution(),
                now: now,
                schedulesToPreserve: [],
                hasChanges: false
            )
        }
        var previousByID: [UUID: ScheduleDTO] = [:]
        for dto in previousDTOs {
            previousByID[dto.id] = dto
        }
        let monitored = activityCenter.monitoredActivityNames
        var pending = PendingPermanentResolution()
        var schedulesToPreserve: [ScheduleDTO] = []
        let currentIDs = Set(schedules.map(\.id))
        for dto in previousByID.values where !currentIDs.contains(dto.id) {
            guard !dto.isTimed, dto.isEffectivelyEnabled(monitoredActivities: monitored) else { continue }
            schedulesToPreserve.append(dto)
            pending.resolvedOrphanActivities.append(
                DeviceActivityName(SharedConstants.scheduleActivityName(for: dto.id))
            )
        }
        for schedule in schedules {
            guard let previous = previousByID[schedule.id],
                !previous.isTimed,
                previous.isEffectivelyEnabled(monitoredActivities: monitored),
                needsPreservation(
                    schedule: schedule,
                    previous: previous,
                    constrainedTo: main,
                    confirmedRemovals: confirmedRemovals,
                    onlyIfScopeChangedBeyondMain: true
                )
            else { continue }
            schedulesToPreserve.append(
                preservationDTO(
                    for: schedule,
                    previous: previous,
                    constrainedTo: main,
                    confirmedRemovals: confirmedRemovals
                )
            )
            if schedule.isEnabled {
                pending.reactivated[schedule.id] = permanentActivationDate(
                    for: schedule,
                    previous: previous,
                    wasEnabled: true,
                    now: now
                )
            }
            pending.resolvedSchedules.append(schedule)
        }
        return ConstrainedSyncPlan(
            schedules: schedules,
            previousByID: previousByID,
            constrainedTo: main,
            confirmedRemovals: confirmedRemovals,
            pending: pending,
            now: now,
            schedulesToPreserve: schedulesToPreserve,
            hasChanges: true
        )
    }

    func commitConstrainedSync(_ plan: ConstrainedSyncPlan) {
        guard plan.hasChanges else { return }
        persistSchedules(
            plan.schedules,
            previousByID: plan.previousByID,
            reactivated: plan.pending.reactivated,
            constrainedTo: plan.constrainedTo,
            confirmedRemovals: plan.confirmedRemovals
        )
        applyPendingMonitorChanges(plan.pending, syncHeartbeatAt: plan.now)
    }

    @discardableResult
    func syncConstrained(
        _ schedules: [BlockSchedule],
        constrainedTo main: SelectionConstraint?,
        confirmedRemovals: FamilyActivitySelection? = nil,
        screenTimeService: any ScreenTimeProviding
    ) -> Bool {
        let previousDTOs = sharedStore.loadSchedules()
        guard !schedules.isEmpty || !previousDTOs.isEmpty else { return false }
        var previousByID: [UUID: ScheduleDTO] = [:]
        for dto in previousDTOs {
            previousByID[dto.id] = dto
        }
        let now = clock()
        let pending = resolvePendingPermanentSchedules(
            schedules: schedules,
            previousByID: previousByID,
            monitored: activityCenter.monitoredActivityNames,
            constrainedTo: main,
            confirmedRemovals: confirmedRemovals,
            screenTimeService: screenTimeService,
            onlyIfScopeChangedBeyondMain: true,
            at: now
        )
        persistSchedules(
            schedules,
            previousByID: previousByID,
            reactivated: pending.reactivated,
            constrainedTo: main,
            confirmedRemovals: confirmedRemovals,
            keepingUnchanged: pending.keepingUnchanged,
            appending: pending.retainedOrphans
        )
        applyPendingMonitorChanges(pending, syncHeartbeatAt: now)
        return true
    }

    func syncAndPersist(
        _ schedule: BlockSchedule,
        allSchedules: [BlockSchedule],
        screenTimeService: any ScreenTimeProviding,
        constrainedTo main: SelectionConstraint? = nil,
        fallbackSelection: FamilyActivitySelection? = nil
    ) throws {
        let previousByID = loadPreviousByID()
        let monitored = activityCenter.monitoredActivityNames
        let previous = previousByID[schedule.id]
        let wasEnabled = previous?.isEffectivelyEnabled(monitoredActivities: monitored) == true
        let rulesChanged: Bool =
            if let previous {
                if (try? FamilyActivitySelection.fromData(previous.selectionData)) != nil {
                    !schedule.hasSameRules(as: previous, constrainedTo: main)
                } else {
                    !schedule.hasSameTimingAndMode(as: previous)
                        || normalizedDomains(schedule.customDomains, constrainedTo: main)
                            != normalizedDomains(previous.customDomains)
                        || (fallbackSelection != nil && fallbackSelection != schedule.selection)
                }
            } else {
                true
            }
        let activates = schedule.isEnabled && (!wasEnabled || rulesChanged)
        let now = clock()
        if let previous, !previous.isTimed, wasEnabled, !schedule.isEnabled || rulesChanged {
            let toPreserve = preservationDTO(
                for: schedule,
                previous: previous,
                constrainedTo: main,
                fallbackSelection: fallbackSelection
            )
            guard screenTimeService.preservePermanentSchedule(toPreserve, at: now) else {
                throw ScheduleRegistrationError.storageUnavailable
            }
        }
        let pending = resolvePendingPermanentSchedules(
            schedules: allSchedules,
            previousByID: previousByID,
            monitored: monitored,
            constrainedTo: main,
            excluding: schedule.id,
            screenTimeService: screenTimeService,
            at: now
        )
        let activationDate =
            activates
            ? permanentActivationDate(
                for: schedule,
                previous: previous,
                wasEnabled: wasEnabled,
                now: now
            )
            : nil
        persistSchedules(
            allSchedules,
            previousByID: previousByID,
            activating: activates ? schedule.id : nil,
            activatedAt: activationDate,
            reactivated: pending.reactivated,
            constrainedTo: main,
            keepingUnchanged: pending.keepingUnchanged,
            appending: pending.retainedOrphans
        )
        applyPendingMonitorChanges(pending)
        screenTimeService.reconcile()
        activityCenter.syncHeartbeat(sharedStore: sharedStore, at: now)
        try sync(schedule)
    }

    fileprivate struct PendingPermanentResolution {
        var keepingUnchanged: [UUID: ScheduleDTO] = [:]
        var reactivated: [UUID: Date] = [:]
        var retainedOrphans: [ScheduleDTO] = []
        var resolvedOrphanActivities: [DeviceActivityName] = []
        var resolvedSchedules: [BlockSchedule] = []
    }

    private func loadPreviousByID() -> [UUID: ScheduleDTO] {
        var previousByID: [UUID: ScheduleDTO] = [:]
        for dto in sharedStore.loadSchedules() {
            previousByID[dto.id] = dto
        }
        return previousByID
    }

    private func resolvePendingPermanentSchedules(
        schedules: [BlockSchedule],
        previousByID: [UUID: ScheduleDTO],
        monitored: Set<String>,
        constrainedTo main: SelectionConstraint?,
        confirmedRemovals: FamilyActivitySelection? = nil,
        excluding targetID: UUID? = nil,
        excludingOrphanID: UUID? = nil,
        screenTimeService: (any ScreenTimeProviding)?,
        onlyIfScopeChangedBeyondMain: Bool = false,
        at now: Date
    ) -> PendingPermanentResolution {
        var result = PendingPermanentResolution()
        let currentIDs = Set(schedules.map(\.id))
        for dto in previousByID.values where !currentIDs.contains(dto.id) && dto.id != excludingOrphanID {
            guard !dto.isTimed, dto.isEffectivelyEnabled(monitoredActivities: monitored) else { continue }
            if let screenTimeService, screenTimeService.preservePermanentSchedule(dto, at: now) {
                result.resolvedOrphanActivities.append(
                    DeviceActivityName(SharedConstants.scheduleActivityName(for: dto.id))
                )
            } else {
                result.retainedOrphans.append(dto)
            }
        }
        for schedule in schedules where schedule.id != targetID {
            guard let previous = previousByID[schedule.id],
                !previous.isTimed,
                previous.isEffectivelyEnabled(monitoredActivities: monitored),
                needsPreservation(
                    schedule: schedule,
                    previous: previous,
                    constrainedTo: main,
                    confirmedRemovals: confirmedRemovals,
                    onlyIfScopeChangedBeyondMain: onlyIfScopeChangedBeyondMain
                )
            else { continue }
            let toPreserve = preservationDTO(
                for: schedule,
                previous: previous,
                constrainedTo: main,
                confirmedRemovals: confirmedRemovals
            )
            if let screenTimeService, screenTimeService.preservePermanentSchedule(toPreserve, at: now) {
                if schedule.isEnabled {
                    result.reactivated[schedule.id] = permanentActivationDate(
                        for: schedule,
                        previous: previous,
                        wasEnabled: true,
                        now: now
                    )
                }
                result.resolvedSchedules.append(schedule)
            } else {
                result.keepingUnchanged[schedule.id] = previous
            }
        }
        return result
    }

    private func preservationDTO(
        for schedule: BlockSchedule,
        previous: ScheduleDTO,
        constrainedTo main: SelectionConstraint?,
        confirmedRemovals: FamilyActivitySelection? = nil,
        fallbackSelection: FamilyActivitySelection? = nil
    ) -> ScheduleDTO {
        if (try? FamilyActivitySelection.fromData(previous.selectionData)) != nil {
            return previous
        }
        let sourceSelection = fallbackSelection ?? schedule.selection
        let effectiveSelection =
            main?.constrain(sourceSelection, confirmedRemovals: confirmedRemovals) ?? sourceSelection
        guard let repairedData = try? effectiveSelection.toData() else {
            return previous
        }
        return ScheduleDTO(
            id: previous.id,
            name: previous.name,
            selectionData: repairedData,
            startHour: previous.startHour,
            startMinute: previous.startMinute,
            durationMinutes: previous.durationMinutes,
            weekdays: previous.weekdays,
            shouldBlock: previous.shouldBlock,
            isTimed: previous.isTimed,
            customDomains: previous.customDomains,
            isEnabled: previous.isEnabled,
            activatedAt: previous.activatedAt
        )
    }

    private func normalizedDomains(_ domains: [String], constrainedTo main: SelectionConstraint? = nil) -> Set<String> {
        Set((main?.intersect(domains) ?? domains).compactMap(DomainNormalizer.normalize))
    }

    private func needsPreservation(
        schedule: BlockSchedule,
        previous: ScheduleDTO,
        constrainedTo main: SelectionConstraint?,
        confirmedRemovals: FamilyActivitySelection?,
        onlyIfScopeChangedBeyondMain: Bool
    ) -> Bool {
        guard schedule.isEnabled else { return true }
        guard schedule.hasSameTimingAndMode(as: previous) else { return true }
        let oldSelection = try? FamilyActivitySelection.fromData(previous.selectionData)
        let newDomains = normalizedDomains(schedule.customDomains, constrainedTo: main)
        if !onlyIfScopeChangedBeyondMain {
            guard newDomains == normalizedDomains(previous.customDomains) else { return true }
            guard let oldSelection else { return false }
            let effectiveSelection = main?.constrain(schedule.selection, previous: oldSelection) ?? schedule.selection
            return oldSelection != effectiveSelection
        }
        let constrainedOldDomains = normalizedDomains(previous.customDomains, constrainedTo: main)
        guard newDomains == constrainedOldDomains else { return true }
        guard let oldSelection else { return false }
        let newSelection =
            main?.constrain(
                schedule.selection,
                previous: oldSelection,
                confirmedRemovals: confirmedRemovals
            ) ?? schedule.selection
        let constrainedOldSelection =
            main?.constrain(
                oldSelection,
                previous: oldSelection,
                confirmedRemovals: confirmedRemovals
            ) ?? oldSelection
        return newSelection != constrainedOldSelection
    }

    private func persistSchedules(
        _ schedules: [BlockSchedule],
        previousByID: [UUID: ScheduleDTO],
        activating activatedID: UUID? = nil,
        activatedAt activationDate: Date? = nil,
        reactivated: [UUID: Date] = [:],
        constrainedTo main: SelectionConstraint? = nil,
        confirmedRemovals: FamilyActivitySelection? = nil,
        keepingUnchanged: [UUID: ScheduleDTO] = [:],
        appending retained: [ScheduleDTO] = []
    ) {
        let resolvedActivation = activationDate ?? clock()
        let saved = schedules.compactMap { schedule -> ScheduleDTO? in
            if let unchanged = keepingUnchanged[schedule.id] {
                return unchanged
            }
            let previous = previousByID[schedule.id]
            let previousSelection = previous.flatMap { try? FamilyActivitySelection.fromData($0.selectionData) }
            let nextActivatedAt =
                reactivated[schedule.id]
                ?? (schedule.id == activatedID ? resolvedActivation : previous?.activatedAt)
            return schedule.toDTO(
                activatedAt: nextActivatedAt,
                constrainedTo: main,
                previousSelection: previousSelection,
                confirmedRemovals: confirmedRemovals
            )
        }
        sharedStore.saveSchedules(saved + retained)
    }

    private func applyPendingMonitorChanges(_ pending: PendingPermanentResolution, syncHeartbeatAt date: Date? = nil) {
        if !pending.resolvedOrphanActivities.isEmpty {
            activityCenter.stopMonitoring(pending.resolvedOrphanActivities)
        }
        for schedule in pending.resolvedSchedules where !schedule.isEnabled || !isRegistered(schedule) {
            try? sync(schedule)
        }
        if let date, !pending.resolvedOrphanActivities.isEmpty || !pending.resolvedSchedules.isEmpty {
            activityCenter.syncHeartbeat(sharedStore: sharedStore, at: date)
        }
    }

    private func permanentActivationDate(
        for schedule: BlockSchedule,
        previous: ScheduleDTO?,
        wasEnabled: Bool,
        now: Date
    ) -> Date {
        guard !schedule.isTimed,
            wasEnabled,
            let previous,
            !previous.isTimed,
            let latestStart = schedule.latestStart(atOrBefore: now),
            latestStart < now || latestStart == previous.latestStart(atOrBefore: now)
        else { return now }
        let cutoff = latestStart.addingTimeInterval(TimeInterval(schedule.effectiveDurationMinutes * 60))
        return max(now, cutoff)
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
                    "Couldn't update this schedule right now. Please try again."
            )
        }
    }
}
