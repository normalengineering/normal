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
        syncAllToSharedStore(schedules, screenTimeService: screenTimeService)
        let enabledIDs = Set(sharedStore.loadSchedules().filter { $0.isEnabled == true }.map(\.id))
        let running = schedules.filter { enabledIDs.contains($0.id) }
        let wanted = Set(running.map { activityName(for: $0).rawValue })
        let stale = activityCenter.monitoredActivityNames.filter { $0.hasPrefix("schedule_") && !wanted.contains($0) }
        if !stale.isEmpty {
            activityCenter.stopMonitoring(stale.map { DeviceActivityName($0) })
        }
        activityCenter.syncHeartbeat(sharedStore: sharedStore, at: clock())
        for schedule in running where !isRegistered(schedule) {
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

    func setCustomDomainsEnabled(
        _ enabled: Bool,
        schedules: [BlockSchedule],
        screenTimeService: any ScreenTimeProviding
    ) {
        if enabled {
            syncAllToSharedStore(schedules, screenTimeService: screenTimeService)
        }
        mirrorCustomDomainsEnabled(enabled)
        registerAll(schedules, screenTimeService: screenTimeService)
    }

    func remove(
        _ schedule: BlockSchedule,
        remaining: [BlockSchedule],
        screenTimeService: any ScreenTimeProviding
    ) {
        activityCenter.stopMonitoring([activityName(for: schedule)])
        syncAllToSharedStore(remaining, screenTimeService: screenTimeService)
        activityCenter.syncHeartbeat(sharedStore: sharedStore, at: clock())
        screenTimeService.reconcile()
    }

    func toggleEnabled(
        _ schedule: BlockSchedule,
        allSchedules: [BlockSchedule],
        screenTimeService: any ScreenTimeProviding
    ) throws {
        schedule.isEnabled.toggle()
        try syncAndPersist(schedule, allSchedules: allSchedules, screenTimeService: screenTimeService)
    }

    func reselect(
        _ schedule: BlockSchedule,
        selection: FamilyActivitySelection,
        customDomains: [String],
        isEnabled: Bool,
        allSchedules: [BlockSchedule],
        screenTimeService: any ScreenTimeProviding
    ) throws {
        let isBlocked = screenTimeService.activeShieldCount() > 0
        guard !isBlocked || !isHoldingBlock(schedule) else { return }
        let wasEnabled = schedule.isEnabled
        schedule.selection = selection
        schedule.customDomains = customDomains
        schedule.isEnabled = isEnabled && (wasEnabled || !isBlocked)
        try persist(
            schedule,
            activates: schedule.isEnabled && (!wasEnabled || schedule.isActive(at: clock())),
            allSchedules: allSchedules,
            screenTimeService: screenTimeService
        )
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
        syncAllToSharedStore(schedules, screenTimeService: screenTimeService)
        activityCenter.syncHeartbeat(sharedStore: sharedStore, at: clock())
        screenTimeService.reconcile()
    }

    func isHoldingBlock(_ schedule: BlockSchedule) -> Bool {
        let enabled = sharedStore.loadSchedules().filter { $0.isEnabled == true }
        let record = enabled.filter { $0.id == schedule.id }
        let unblocks = enabled.filter { !$0.shouldBlock }
        let planWithoutTimers = shieldPlanner(
            manual: sharedStore.loadManualBlockState() ?? ManualBlockState(),
            timedUnblocks: [],
            at: clock(),
            customDomainsEnabled: sharedStore.isCustomDomainsEnabled()
        )
        return ([[]] + unblocks.map { [$0] }).contains {
            planWithoutTimers($0).lifts(planWithoutTimers($0 + record))
        }
    }

    func syncAllToSharedStore(
        _ schedules: [BlockSchedule],
        activating activatedID: UUID? = nil,
        screenTimeService: any ScreenTimeProviding
    ) {
        let now = clock()
        let isBlocked = screenTimeService.activeShieldCount() > 0
        let stored = sharedStore.loadSchedules()
        let monitored = activityCenter.monitoredActivityNames
        let enabled = stored.filter { $0.isEffectivelyEnabled(monitoredActivities: monitored) }
        let blocks = enabled.filter(\.shouldBlock)
        let unblocks = enabled.filter { !$0.shouldBlock }
        let customDomainsEnabled = sharedStore.isCustomDomainsEnabled()
        let manual = sharedStore.loadManualBlockState() ?? ManualBlockState()
        let plan = shieldPlanner(manual: manual, at: now, customDomainsEnabled: customDomainsEnabled)
        let planWithoutTimers = shieldPlanner(
            manual: manual, timedUnblocks: [], at: now, customDomainsEnabled: customDomainsEnabled)

        func isHolding(_ record: ScheduleDTO) -> Bool {
            let opposite = record.shouldBlock ? unblocks : blocks
            return enabled.contains { $0.id == record.id } && plan(opposite + [record]) != plan(opposite)
        }

        func liftsLiveBlock(_ record: ScheduleDTO) -> Bool {
            let current = enabled.filter { $0.id == record.id }
            let currentPlan = isBlocked ? planWithoutTimers : plan
            return ([[]] + blocks.map { [$0] }).contains { planWithoutTimers($0 + [record]).lifts(currentPlan($0 + current)) }
        }

        sharedStore.saveSchedules(
            schedules.compactMap { schedule in
                let previous = stored.first { $0.id == schedule.id }
                let lastActive = previous?.activatedAt ?? .distantPast
                let isWaiting = previous?.isWaitingForNextStart(at: now) == true
                guard schedule.isInSyncWithAppSelect else {
                    guard var record = previous ?? schedule.toDTO() else { return nil }
                    let start = record.currentStart(at: now)
                    let isFinishing = record.weekdays.isEmpty && record.isEnabled == true
                    record.isEnabled = schedule.isEnabled && start != nil && (isFinishing || isHolding(record))
                    record.weekdays = []
                    record.durationMinutes = max(record.durationMinutes, BlockSchedule.minimumDurationMinutes)
                    record.activatedAt = isWaiting ? nil : [start, record.activatedAt].compactMap { $0 }.max()
                    if record.shouldBlock, !isFinishing, !customDomainsEnabled {
                        record.customDomains = []
                    }
                    return record
                }
                let activates = schedule.id == activatedID
                guard var record = schedule.toDTO(activatedAt: activates ? now : previous?.activatedAt) else { return nil }
                if schedule.isEnabled, let previous, previous.weekdays.isEmpty || isWaiting,
                    let start = record.currentStart(at: now)
                {
                    let wasOff = previous.isEnabled != true || manual.applications.baseline.date > lastActive
                    let missedStart = isWaiting || (wasOff && start > lastActive)
                    if (!schedule.isTimed && missedStart && !activates)
                        || (!schedule.shouldBlock && liftsLiveBlock(record))
                    {
                        record.waitForNextStart(at: now)
                    }
                }
                return record
            })
    }

    private func shieldPlanner(
        manual: ManualBlockState,
        timedUnblocks: [TimedUnblockDTO]? = nil,
        at date: Date,
        customDomainsEnabled: Bool
    ) -> ([ScheduleDTO]) -> ShieldPlan {
        let timedUnblocks = timedUnblocks ?? sharedStore.loadTimedUnblocks()
        return { schedules in
            ShieldResolver.plan(
                manual: manual,
                enabledSchedules: schedules,
                timedUnblocks: timedUnblocks,
                customDomainsEnabled: customDomainsEnabled,
                at: date
            )
        }
    }

    func syncAndPersist(
        _ schedule: BlockSchedule,
        allSchedules: [BlockSchedule],
        screenTimeService: any ScreenTimeProviding
    ) throws {
        let previous = sharedStore.loadSchedules().first { $0.id == schedule.id }
        let wasEnabled = previous?.isEffectivelyEnabled(monitoredActivities: activityCenter.monitoredActivityNames) == true
        let rulesChanged = previous.map { !schedule.hasSameRules(as: $0) } ?? true
        let activates = schedule.isEnabled && (!wasEnabled || (schedule.isTimed && rulesChanged))
        try persist(schedule, activates: activates, allSchedules: allSchedules, screenTimeService: screenTimeService)
    }

    private func persist(
        _ schedule: BlockSchedule,
        activates: Bool,
        allSchedules: [BlockSchedule],
        screenTimeService: any ScreenTimeProviding
    ) throws {
        syncAllToSharedStore(
            allSchedules, activating: activates ? schedule.id : nil, screenTimeService: screenTimeService)
        screenTimeService.reconcile()
        activityCenter.syncHeartbeat(sharedStore: sharedStore, at: clock())
        try sync(schedule)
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

extension ShieldPlan {
    fileprivate func lifts(_ current: ShieldPlan) -> Bool {
        !current.selection.isSubset(of: selection) || !current.customDomains.isSubset(of: customDomains)
    }
}

enum ScheduleRegistrationError: LocalizedError {
    case tooManyActivities

    var errorDescription: String? {
        String(
            localized:
                "Saved, but iOS only tracks 20 schedules and timers at once, so this schedule may start or end up to 30 minutes late. Turn off another schedule to make it exact."
        )
    }
}
