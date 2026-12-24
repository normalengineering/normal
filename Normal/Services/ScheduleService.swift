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
        syncAllToSharedStore(schedules, constrainedTo: main)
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

    func syncCustomDomainsToggle(
        _ enabled: Bool,
        schedules: [BlockSchedule],
        hasCompletedOnboarding: Bool,
        screenTimeService: any ScreenTimeProviding,
        constrainedTo main: SelectionConstraint?
    ) {
        mirrorCustomDomainsEnabled(enabled)
        if enabled, hasCompletedOnboarding {
            registerAll(schedules, screenTimeService: screenTimeService, constrainedTo: main)
        } else {
            screenTimeService.reconcile()
        }
    }

    func remove(
        _ schedule: BlockSchedule,
        remaining: [BlockSchedule],
        screenTimeService: any ScreenTimeProviding,
        constrainedTo main: SelectionConstraint? = nil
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
        syncAllToSharedStore(remaining, constrainedTo: main)
        activityCenter.syncHeartbeat(sharedStore: sharedStore, at: now)
        screenTimeService.reconcile()
    }

    func update(
        _ schedule: BlockSchedule,
        allSchedules: [BlockSchedule],
        screenTimeService: any ScreenTimeProviding,
        constrainedTo main: SelectionConstraint? = nil,
        edit: (BlockSchedule) -> Void
    ) throws {
        let snapshot = BlockSchedule.Snapshot(schedule)
        edit(schedule)
        do {
            try syncAndPersist(
                schedule,
                allSchedules: allSchedules,
                screenTimeService: screenTimeService,
                constrainedTo: main
            )
        } catch ScheduleRegistrationError.storageUnavailable {
            snapshot.restore(to: schedule)
            throw ScheduleRegistrationError.storageUnavailable
        }
    }

    func toggleEnabled(
        _ schedule: BlockSchedule,
        allSchedules: [BlockSchedule],
        screenTimeService: any ScreenTimeProviding,
        constrainedTo main: SelectionConstraint? = nil
    ) throws {
        try update(
            schedule,
            allSchedules: allSchedules,
            screenTimeService: screenTimeService,
            constrainedTo: main
        ) {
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
        constrainedTo main: SelectionConstraint? = nil
    ) {
        persistSchedules(
            schedules,
            previousByID: loadPreviousByID(),
            constrainedTo: main
        )
    }

    struct ConstrainedSyncPlan {
        fileprivate let nextDTOs: [ScheduleDTO]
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
        let previousByID = Dictionary(previousDTOs.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        let now = clock()
        guard !schedules.isEmpty || !previousDTOs.isEmpty else {
            return ConstrainedSyncPlan(
                nextDTOs: [],
                now: now,
                schedulesToPreserve: [],
                hasChanges: false
            )
        }
        let monitored = activityCenter.monitoredActivityNames
        var schedulesToPreserve: [ScheduleDTO] = []
        var reactivated: [UUID: Date] = [:]
        for schedule in schedules {
            guard let previous = previousByID[schedule.id],
                !previous.isTimed,
                previous.isEffectivelyEnabled(monitoredActivities: monitored),
                scopeChangedBeyondMain(
                    schedule: schedule,
                    previous: previous,
                    constrainedTo: main,
                    confirmedRemovals: confirmedRemovals
                )
            else { continue }
            schedulesToPreserve.append(previous)
            if schedule.isEnabled {
                reactivated[schedule.id] = permanentActivationDate(
                    for: schedule,
                    previous: previous,
                    wasEnabled: true,
                    now: now
                )
            }
        }
        let nextDTOs = buildDTOs(
            schedules,
            previousByID: previousByID,
            reactivated: reactivated,
            constrainedTo: main,
            confirmedRemovals: confirmedRemovals
        )
        return ConstrainedSyncPlan(
            nextDTOs: nextDTOs,
            now: now,
            schedulesToPreserve: schedulesToPreserve,
            hasChanges: nextDTOs != previousDTOs
        )
    }

    func commitConstrainedSync(_ plan: ConstrainedSyncPlan) {
        guard plan.hasChanges else { return }
        sharedStore.saveSchedules(plan.nextDTOs)
    }

    func syncAndPersist(
        _ schedule: BlockSchedule,
        allSchedules: [BlockSchedule],
        screenTimeService: any ScreenTimeProviding,
        constrainedTo main: SelectionConstraint? = nil
    ) throws {
        let previousByID = loadPreviousByID()
        let previous = previousByID[schedule.id]
        let wasEnabled = previous?.isEffectivelyEnabled(monitoredActivities: activityCenter.monitoredActivityNames) == true
        let rulesChanged = previous.map { !schedule.hasSameRules(as: $0, constrainedTo: main) } ?? true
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
        var clearSelection = clearsPreservedUnblocks ? schedule.selection : FamilyActivitySelection()
        var clearDomains = clearsPreservedUnblocks ? schedule.customDomains : []
        if clearsPreservedUnblocks, let previous, !previous.isTimed, !previous.shouldBlock {
            if let old = try? FamilyActivitySelection.fromData(previous.selectionData) {
                clearSelection = clearSelection.union(old)
            }
            clearDomains += previous.customDomains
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
        persistSchedules(
            allSchedules,
            previousByID: previousByID,
            activating: activates ? schedule.id : nil,
            activatedAt: activationDate,
            constrainedTo: main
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

    private func loadPreviousByID() -> [UUID: ScheduleDTO] {
        var previousByID: [UUID: ScheduleDTO] = [:]
        for dto in sharedStore.loadSchedules() {
            previousByID[dto.id] = dto
        }
        return previousByID
    }

    private func buildDTOs(
        _ schedules: [BlockSchedule],
        previousByID: [UUID: ScheduleDTO],
        activating activatedID: UUID? = nil,
        activatedAt activationDate: Date? = nil,
        reactivated: [UUID: Date] = [:],
        constrainedTo main: SelectionConstraint? = nil,
        confirmedRemovals: FamilyActivitySelection? = nil
    ) -> [ScheduleDTO] {
        let resolvedActivation = activationDate ?? clock()
        return schedules.compactMap { schedule -> ScheduleDTO? in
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
    }

    private func persistSchedules(
        _ schedules: [BlockSchedule],
        previousByID: [UUID: ScheduleDTO],
        activating activatedID: UUID? = nil,
        activatedAt activationDate: Date? = nil,
        reactivated: [UUID: Date] = [:],
        constrainedTo main: SelectionConstraint? = nil,
        confirmedRemovals: FamilyActivitySelection? = nil
    ) {
        let saved = buildDTOs(
            schedules,
            previousByID: previousByID,
            activating: activatedID,
            activatedAt: activationDate,
            reactivated: reactivated,
            constrainedTo: main,
            confirmedRemovals: confirmedRemovals
        )
        sharedStore.saveSchedules(saved)
    }

    private func normalizedDomains(_ domains: [String], constrainedTo main: SelectionConstraint?) -> Set<String> {
        Set((main?.intersect(domains) ?? domains).compactMap(DomainNormalizer.normalize))
    }

    private func scopeChangedBeyondMain(
        schedule: BlockSchedule,
        previous: ScheduleDTO,
        constrainedTo main: SelectionConstraint?,
        confirmedRemovals: FamilyActivitySelection?
    ) -> Bool {
        guard schedule.isEnabled, schedule.hasSameTimingAndMode(as: previous) else { return true }
        let newDomains = normalizedDomains(schedule.customDomains, constrainedTo: main)
        let constrainedOldDomains = normalizedDomains(previous.customDomains, constrainedTo: main)
        guard newDomains == constrainedOldDomains else { return true }
        guard let oldSelection = try? FamilyActivitySelection.fromData(previous.selectionData) else { return false }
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
