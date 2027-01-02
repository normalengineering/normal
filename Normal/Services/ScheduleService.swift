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
    let pendingEdits: PendingEdits?
    private(set) var needsMonitoringRetry = false

    init(
        activityCenter: any DeviceActivityProviding = DeviceActivityCenter(),
        sharedStore: any SharedStoreProviding = SharedStore(),
        pendingEdits: PendingEdits? = nil,
        clock: @escaping () -> Date = { .now }
    ) {
        self.activityCenter = activityCenter
        self.sharedStore = sharedStore
        self.clock = clock
        self.pendingEdits = pendingEdits
    }

    @discardableResult
    func recoverPendingEdits(screenTimeService: any ScreenTimeProviding, repairStaleSchedules: Bool = true) -> Bool {
        guard let pendingEdits else { return true }
        let recovered = try? SharedFileLock.withLock(at: sharedStore.lockURL) {
            let now = clock()
            let recovered = try pendingEdits.recoverSchedule(in: sharedStore, screenTime: screenTimeService, at: now)
            let repaired =
                try repairStaleSchedules
                && finishInterruptedRepairs(in: pendingEdits.container, screenTimeService: screenTimeService, at: now)
            guard recovered || repaired else { return true }
            return screenTimeService.reconcile(at: now)
        }
        return recovered == true
    }

    @discardableResult
    func refreshBlocks(in context: ModelContext, screenTime: ScreenTimeService, timers: TimedUnblockService) -> Bool {
        let ready =
            timers.refresh(screenTimeService: screenTime)
            && registerSavedSchedules(in: context, screenTimeService: screenTime, onlyIfStale: false)
        screenTime.isCheckingBlocks = !ready
        return ready
    }

    func repairStaleSchedules(screenTimeService: any ScreenTimeProviding) -> Bool {
        guard let pendingEdits else { return true }
        return registerSavedSchedules(in: pendingEdits.container.mainContext, screenTimeService: screenTimeService, onlyIfStale: true)
    }

    private func registerSavedSchedules(in context: ModelContext, screenTimeService: any ScreenTimeProviding, onlyIfStale: Bool) -> Bool {
        do {
            let reader = pendingEdits == nil ? context : ModelContext(context.container)
            let main = try SelectionConstraint(in: reader)
            let schedules = try reader.fetch(FetchDescriptor<BlockSchedule>())
            let stale = schedules.filter { $0.isEnabled && main.needsSync($0) }
            if onlyIfStale && stale.isEmpty { return true }
            guard registerAll(schedules, selection: main, screenTimeService: screenTimeService) else { return false }
            for disabled in stale {
                let schedule = context.model(for: disabled.persistentModelID) as? BlockSchedule
                schedule?.isEnabled = false
            }
            return true
        } catch {
            return false
        }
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
        selection: SelectionConstraint,
        screenTimeService: any ScreenTimeProviding
    ) -> Bool {
        do {
            try commit(screenTimeService) { now in
                _ = try pendingEdits?.recoverSchedule(in: sharedStore, screenTime: screenTimeService, at: now)
                try saveSelection(
                    selection, schedules: schedules, in: schedules.first?.modelContext,
                    screenTimeService: screenTimeService, at: now
                )
            }
        } catch {
            return false
        }
        let wanted = Set(schedules.filter(\.isEnabled).map { activityName(for: $0).rawValue })
        let stale = activityCenter.monitoredActivityNames.filter { $0.hasPrefix("schedule_") && !wanted.contains($0) }
        if !stale.isEmpty {
            activityCenter.stopMonitoring(stale.map { DeviceActivityName($0) })
        }
        let heartbeatActive = activityCenter.syncHeartbeat(sharedStore: sharedStore, at: clock())
        for schedule in schedules where schedule.isEnabled && !isRegistered(schedule) {
            try? sync(schedule)
        }
        checkMonitoringCoverage(schedules, heartbeatActive: heartbeatActive)
        return true
    }

    private func checkMonitoringCoverage(_ schedules: [BlockSchedule], heartbeatActive: Bool) {
        needsMonitoringRetry = !heartbeatActive && schedules.contains { $0.isEnabled && !isRegistered($0) }
    }

    @discardableResult
    func saveSelection(
        _ selection: SelectionConstraint,
        replacing old: SelectionConstraint? = nil,
        schedules: [BlockSchedule],
        in context: ModelContext?,
        screenTimeService: any ScreenTimeProviding,
        at now: Date,
        correcting activations: [UUID: ScheduleActivationCorrection] = [:]
    ) throws -> [BlockSchedule] {
        let previousSchedules = sharedStore.loadSchedules()
        if !previousSchedules.isEmpty,
            previousSchedules.contains(where: { $0.isEnabled == nil }) || sharedStore.loadManualBlockState() == nil,
            !screenTimeService.reconcile(at: now)
        {
            throw ScheduleRegistrationError.storageUnavailable
        }
        let enabled = Set(schedules.filter(\.isEnabled).map(\.id))
        func invalidatedIDs(in list: SelectionConstraint) -> Set<UUID> {
            var ids = Set(schedules.filter { list.needsSync($0) }.map(\.id))
            for previous in previousSchedules where !enabled.contains(previous.id) && list.needsSync(previous) {
                ids.insert(previous.id)
            }
            return ids
        }

        var invalidated = invalidatedIDs(in: selection)
        var beforeRepair: ManualBlockState?
        if let old {
            let alreadyInvalid = invalidatedIDs(in: old)
            beforeRepair = repairManualState(discarding: alreadyInvalid, selection: old, confirmLegacyBlocks: false)
            invalidated.formUnion(alreadyInvalid)
        }
        let disabled = schedules.filter { $0.isEnabled && invalidated.contains($0.id) }
        for schedule in disabled {
            schedule.isEnabled = false
        }
        try save(context) {
            if let beforeRepair { sharedStore.saveManualBlockState(beforeRepair) }
            for schedule in disabled { schedule.isEnabled = true }
        }
        repairManualState(discarding: invalidated, selection: selection)
        sharedStore.setCustomDomainsEnabled(selection.customDomainsEnabled)
        syncAllToSharedStore(schedules, correcting: activations)
        return disabled
    }

    @discardableResult
    private func repairManualState(
        discarding ids: Set<UUID>,
        selection: SelectionConstraint? = nil, confirmLegacyBlocks: Bool = true
    ) -> ManualBlockState? {
        guard let saved = sharedStore.loadManualBlockState() else { return nil }
        var state = saved
        if let selection {
            let kept = selection.selection
            state.applications.reconcileLegacyBlocks(in: kept.applicationTokens, confirm: confirmLegacyBlocks)
            state.webDomains.reconcileLegacyBlocks(in: kept.webDomainTokens, confirm: confirmLegacyBlocks)
            state.categories.reconcileLegacyBlocks(in: kept.categoryTokens, confirm: confirmLegacyBlocks)
            state.customDomains.reconcileLegacyBlocks(in: selection.domains, confirm: confirmLegacyBlocks)
        }
        if !ids.isEmpty {
            state.applications.discardSchedules(ids)
            state.webDomains.discardSchedules(ids)
            state.categories.discardSchedules(ids)
            state.customDomains.discardSchedules(ids)
        }
        guard state != saved else { return nil }
        sharedStore.saveManualBlockState(state)
        return saved
    }

    private func finishInterruptedRepairs(
        in container: ModelContainer, screenTimeService: any ScreenTimeProviding, at now: Date
    ) throws -> Bool {
        let reader = ModelContext(container)
        let main = try SelectionConstraint(in: reader)
        let stored = sharedStore.loadSchedules()
        var stale = Set(stored.filter { main.needsSync($0) }.map(\.id))
        guard !stale.isEmpty else { return false }
        let enabled = FetchDescriptor<BlockSchedule>(predicate: #Predicate { $0.isEnabled })
        stale.subtract(try reader.fetch(enabled).map(\.id))
        if sharedStore.loadManualBlockState() == nil, !screenTimeService.reconcile(at: now) {
            throw ScheduleRegistrationError.storageUnavailable
        }
        let repaired = repairManualState(discarding: stale, selection: main, confirmLegacyBlocks: false)
        guard !stale.isEmpty else { return repaired != nil }
        sharedStore.saveSchedules(stored.filter { !stale.contains($0.id) })
        return true
    }

    private func isRegistered(_ schedule: BlockSchedule) -> Bool {
        activityCenter.registeredSchedule(for: activityName(for: schedule))?
            .hasSameWindow(as: makeDeviceSchedule(for: schedule)) == true
    }

    func remove(
        _ schedule: BlockSchedule,
        remaining: [BlockSchedule],
        screenTimeService: any ScreenTimeProviding,
        hasEditAccess: () -> Bool
    ) throws {
        let activity = activityName(for: schedule)
        let now = try commitEdit(screenTimeService, editing: schedule, hasEditAccess: hasEditAccess) { now, main in
            let id = schedule.id
            let invalid = main?.needsSync(schedule) == true
            let staged = schedule.modelContext != nil && !invalid
            var manual = sharedStore.loadManualBlockState()
            if !invalid, let previous = sharedStore.loadSchedules().first(where: { $0.id == id }),
                !previous.isTimed,
                previous.isEffectivelyEnabled(monitoredActivities: activityCenter.monitoredActivityNames)
            {
                manual = try sharedStore.preserving(previous, at: now)
            }
            if let context = schedule.modelContext {
                if context.hasChanges { try save(context) }
                if !invalid {
                    try pendingEdits?.schedule.stage(.init(id: id, manual: manual))
                }
                let writer = ModelContext(context.container, isAutosaveEnabled: false)
                writer.delete(writer.model(for: schedule.persistentModelID))
                try save(writer) { pendingEdits?.schedule.clear() }
            }
            if invalid {
                repairManualState(discarding: [id], selection: main)
            } else if var manual {
                manual.retireSchedule(id)
                sharedStore.saveManualBlockState(manual)
            }
            syncAllToSharedStore(remaining)
            if staged, pendingEdits?.schedule.clear() == false { screenTimeService.isCheckingBlocks = true }
        }
        activityCenter.stopMonitoring([activity])
        let heartbeatActive = activityCenter.syncHeartbeat(sharedStore: sharedStore, at: now)
        checkMonitoringCoverage(remaining, heartbeatActive: heartbeatActive)
    }

    func update(
        _ schedule: BlockSchedule,
        allSchedules: [BlockSchedule],
        screenTimeService: any ScreenTimeProviding,
        hasEditAccess: () -> Bool,
        edit: (BlockSchedule) -> Void
    ) throws {
        let snapshot = BlockSchedule.Snapshot(schedule)
        edit(schedule)
        do {
            try syncAndPersist(
                schedule,
                allSchedules: allSchedules,
                screenTimeService: screenTimeService,
                hasEditAccess: hasEditAccess,
                replacing: snapshot
            )
        } catch let error as ScheduleRegistrationError where error != .tooManyActivities {
            let saved = schedule.modelContext?.hasChanges == false
            snapshot.restore(to: schedule)
            if saved { try save(schedule.modelContext) }
            throw error
        }
    }

    func toggleEnabled(
        _ schedule: BlockSchedule,
        allSchedules: [BlockSchedule],
        screenTimeService: any ScreenTimeProviding,
        hasEditAccess: () -> Bool
    ) throws {
        try update(schedule, allSchedules: allSchedules, screenTimeService: screenTimeService, hasEditAccess: hasEditAccess) {
            $0.isEnabled.toggle()
        }
    }

    @discardableResult
    func disableAll(
        _ schedules: [BlockSchedule],
        screenTimeService: any ScreenTimeProviding
    ) -> Bool {
        do {
            try commit(screenTimeService) { now in
                _ = try pendingEdits?.recoverSchedule(in: sharedStore, screenTime: screenTimeService, at: now)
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

    private func syncAllToSharedStore(
        _ schedules: [BlockSchedule], activating activated: ScheduleDTO? = nil,
        correcting activations: [UUID: ScheduleActivationCorrection] = [:]
    ) {
        var previous: [UUID: ScheduleDTO] = [:]
        for dto in sharedStore.loadSchedules() {
            previous[dto.id] = dto
        }
        sharedStore.saveSchedules(
            schedules.compactMap { schedule in
                if let activated, activated.id == schedule.id { return activated }
                let stored = previous[schedule.id]
                if let stored, stored.isEnabled == nil, stored.activatedAt != nil || stored.startsAfter != nil,
                    !schedule.hasSameRules(as: stored)
                {
                    if schedule.isTimed {
                        return schedule.toDTO(startsAfter: stored.startsAfter ?? sharedStore.loadManualBlockState()?.migratedAt)
                    }
                    let now = clock()
                    return schedule.toDTO(activatedAt: now, startsAfter: now)
                }
                if let stored, let correction = activations[schedule.id], stored.activatedAt == correction.original, schedule.isEnabled {
                    return schedule.toDTO(activatedAt: correction.windowStart)
                }
                return schedule.toDTO(activatedAt: stored?.activatedAt, startsAfter: stored?.startsAfter)
            })
    }

    func syncAndPersist(
        _ schedule: BlockSchedule,
        allSchedules: [BlockSchedule],
        screenTimeService: any ScreenTimeProviding,
        hasEditAccess: () -> Bool,
        replacing original: BlockSchedule.Snapshot? = nil
    ) throws {
        let now = try commitEdit(screenTimeService, editing: schedule, hasEditAccess: hasEditAccess) { now, main in
            if let main {
                if let original, main.needsSync(selection: original.selection, customDomains: original.customDomains) {
                    if !original.isEnabled && schedule.isEnabled { throw ScheduleRegistrationError.needsUpdate }
                    schedule.isEnabled = false
                    try save(schedule.modelContext)
                    repairManualState(discarding: [schedule.id], selection: main)
                    syncAllToSharedStore(allSchedules)
                    return
                }
                if schedule.isEnabled, main.needsSync(schedule) {
                    throw ScheduleRegistrationError.needsUpdate
                }
            }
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
            let kept = preserves ? previous.flatMap { preservedDTO(for: $0, after: schedule) } : nil
            let manual = try kept.map { try sharedStore.preserving($0, at: now) }
            var activated = activates ? schedule.toDTO(activatedAt: now, startsAfter: !schedule.isTimed && wasEnabled ? now : nil) : nil
            let staged = schedule.modelContext != nil && (activates || (wasEnabled && !schedule.isEnabled))
            if let pendingEdits, staged {
                guard let target = activated ?? schedule.toDTO(activatedAt: previous?.activatedAt, startsAfter: previous?.startsAfter)
                else { throw ScheduleRegistrationError.storageUnavailable }
                let edit = try PendingEdits.ScheduleEdit(id: schedule.id, target: target, manual: manual ?? sharedStore.loadManualBlockState())
                try pendingEdits.stage(edit, in: sharedStore)
                if activates { activated = edit.target }
            }
            try save(schedule.modelContext) { pendingEdits?.clearSchedule(activated, in: sharedStore) }
            if let manual { sharedStore.saveManualBlockState(manual) }
            syncAllToSharedStore(allSchedules, activating: activated)
            if staged, pendingEdits?.clearSchedule(activated, in: sharedStore) == false { screenTimeService.isCheckingBlocks = true }
        }
        let heartbeatActive = activityCenter.syncHeartbeat(sharedStore: sharedStore, at: now)
        defer { checkMonitoringCoverage(allSchedules, heartbeatActive: heartbeatActive) }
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

    func selectionForEdit(
        in container: ModelContainer?, editing id: UUID? = nil, screenTime: any ScreenTimeProviding
    ) throws -> SelectionConstraint? {
        guard !screenTime.isCheckingBlocks else { throw ScheduleRegistrationError.storageUnavailable }
        do {
            guard try pendingEdits?.hasPendingChanges != true else { throw ScheduleRegistrationError.storageUnavailable }
            guard let container else { return nil }
            let reader = ModelContext(container)
            let main = try SelectionConstraint(in: reader)
            let enabled = try reader.fetch(FetchDescriptor<BlockSchedule>(predicate: #Predicate { $0.isEnabled }))
            let stale = enabled.filter { main.needsSync($0) }
            guard stale.allSatisfy({ $0.id == id }),
                !sharedStore.loadSchedules().contains(where: { $0.isEnabled != false && $0.id != stale.first?.id && main.needsSync($0) })
            else { throw ScheduleRegistrationError.storageUnavailable }
            return main
        } catch {
            screenTime.isCheckingBlocks = true
            throw ScheduleRegistrationError.storageUnavailable
        }
    }

    private func commitEdit(
        _ screenTimeService: any ScreenTimeProviding,
        editing schedule: BlockSchedule,
        hasEditAccess: () -> Bool,
        changes: (Date, SelectionConstraint?) throws -> Void
    ) throws -> Date {
        try commit(screenTimeService) { now in
            let main = try selectionForEdit(in: schedule.modelContext?.container, editing: schedule.id, screenTime: screenTimeService)
            guard screenTimeService.reconcile(at: now) else { throw ScheduleRegistrationError.storageUnavailable }
            guard hasEditAccess() else { throw ScheduleRegistrationError.editingBlocked }
            try changes(now, main)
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
            activatedAt: previous.activatedAt,
            startsAfter: previous.startsAfter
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
    case editingBlocked
    case needsUpdate

    var errorDescription: String? {
        switch self {
        case .tooManyActivities:
            String(
                localized:
                    "Saved, but iOS only tracks 20 schedules and timers at once, so this schedule may start or end up to 30 minutes late. Turn off another schedule to make it exact."
            )
        case .needsUpdate:
            String(localized: "Choose apps or websites in this schedule again before turning it on.")
        case .storageUnavailable, .editingBlocked:
            String(
                localized:
                    "Couldn't update this schedule right now. Try again."
            )
        }
    }
}

struct ScheduleActivationCorrection: Codable {
    let original: Date?
    let windowStart: Date

    static func forUnblock(_ schedules: [ScheduleDTO], migratedAt: Date?, at date: Date) -> [UUID: Self] {
        var corrections: [UUID: Self] = [:]
        for schedule in schedules where schedule.isEnabled != false {
            let activation = schedule.effectiveActivation(migratedAt: migratedAt)
            guard activation > date || (schedule.startsAfter ?? .distantPast) > date,
                let start = schedule.latestStart(atOrBefore: date)
            else { continue }
            corrections[schedule.id] = Self(original: schedule.activatedAt, windowStart: start)
        }
        return corrections
    }
}
