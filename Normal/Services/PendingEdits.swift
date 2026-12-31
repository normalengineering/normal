import Foundation
import ManagedSettings
import SwiftData

struct PendingEdits {
    let container: ModelContainer
    let directory: URL

    var schedule: EditFile<ScheduleEdit> {
        EditFile(url: directory.appending(path: "pending-schedule.plist"))
    }

    var group: EditFile<GroupEdit> {
        EditFile(url: directory.appending(path: "pending-group.plist"))
    }

    private func recoverGroup(
        in store: any SharedStoreProviding, screenTime: any ScreenTimeProviding, at now: Date,
        cancel: (UUID) -> Void
    ) throws {
        guard let edit = try group.read() else { return }
        guard let matches = try? edit.matchesSavedGroup(in: container) else {
            throw ScheduleRegistrationError.storageUnavailable
        }
        if matches {
            edit.apply(to: store, at: now, cancel: cancel)
            guard screenTime.reconcile(at: now) else { throw ScheduleRegistrationError.storageUnavailable }
            if let timer = edit.timer, timer.endDate <= now, store.findTimedUnblock(activityName: timer.activityName) == nil {
                cancel(edit.id)
            }
        }
        guard group.clear() else { throw ScheduleRegistrationError.storageUnavailable }
    }

    var selection: EditFile<SelectionEdit> {
        EditFile(url: directory.appending(path: "pending-selection.plist"))
    }

    var hasPendingChanges: Bool {
        get throws { try group.stagedData() != nil || schedule.stagedData() != nil || selection.stagedData() != nil }
    }

    func recover(
        screenTime: any ScreenTimeProviding, timers: TimedUnblockService, scheduleService: ScheduleService,
        repairStaleSchedules: Bool = true, stopped: inout [String]
    ) throws {
        try recoverGroup(in: timers.sharedStore, screenTime: screenTime, at: timers.now) { id in
            let name = timers.clearStoredGroupTimer(groupId: id) ?? SharedConstants.groupTimedUnblockActivityName(for: id)
            stopped.append(name)
        }
        guard scheduleService.recoverPendingEdits(screenTimeService: screenTime, repairStaleSchedules: repairStaleSchedules) else {
            throw ScheduleRegistrationError.storageUnavailable
        }
        try recoverSelection(screenTime: screenTime, timers: timers, scheduleService: scheduleService, stopped: &stopped)
    }

    private func recoverSelection(
        screenTime: any ScreenTimeProviding, timers: TimedUnblockService, scheduleService: ScheduleService, stopped: inout [String]
    ) throws {
        guard let edit = try selection.read() else { return }
        let reader = ModelContext(container)
        let current = try SelectionConstraint(in: reader)
        if current == edit.target {
            let now = timers.now
            let schedules = try reader.fetch(FetchDescriptor<BlockSchedule>())
            try scheduleService.saveSelection(
                current, schedules: schedules, in: reader,
                screenTimeService: screenTime, at: now, correcting: edit.release?.activations ?? [:]
            )
            guard edit.finish(screenTime: screenTime, timers: timers, stopped: &stopped, at: now, through: edit.date) else {
                throw ScheduleRegistrationError.storageUnavailable
            }
        }
        guard selection.clear() else { throw ScheduleRegistrationError.storageUnavailable }
    }

    struct EditFile<Value: Codable> {
        let url: URL

        func stage(_ value: Value) throws {
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                let data = try PropertyListEncoder().encode(value)
                try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            } catch {
                throw ScheduleRegistrationError.storageUnavailable
            }
        }

        fileprivate func stagedData() throws -> Data? {
            do {
                return try Data(contentsOf: url)
            } catch CocoaError.fileReadNoSuchFile {
                return nil
            }
        }

        func read() throws -> Value? {
            do {
                guard let data = try stagedData() else { return nil }
                return try PropertyListDecoder().decode(Value.self, from: data)
            } catch is DecodingError {
                clear()
                return nil
            } catch {
                throw ScheduleRegistrationError.storageUnavailable
            }
        }

        @discardableResult
        func clear() -> Bool {
            (try? FileManager.default.removeItem(at: url)) != nil
        }
    }

    struct ScheduleEdit: Codable {
        let id: UUID
        let target: ScheduleDTO?
        private let clearsPriorUnblocks: Bool?
        private let applications: [ApplicationToken: ManualEntry]?
        private let categories: [ActivityCategoryToken: ManualEntry]?
        private let webDomains: [WebDomainToken: ManualEntry]?
        private let customDomains: [String: ManualEntry]?

        init(id: UUID, target: ScheduleDTO? = nil, manual: ManualBlockState?) throws {
            guard let manual else { throw ScheduleRegistrationError.storageUnavailable }
            self.id = id
            self.target = target
            if let target, target.isEnabled == true, let activation = target.activatedAt {
                clearsPriorUnblocks = target.hasStartedTimedUnblock(at: activation)
            } else {
                clearsPriorUnblocks = nil
            }
            applications = manual.applications.scheduleEntries[id]
            categories = manual.categories.scheduleEntries[id]
            webDomains = manual.webDomains.scheduleEntries[id]
            customDomains = manual.customDomains.scheduleEntries[id]
        }

        func restore(into manual: inout ManualBlockState, alreadyPublished: Bool) {
            let trustPublishedUnblocks = alreadyPublished && target?.isEnabled == true && target?.isTimed == true && target?.shouldBlock == false
            func restore<Token>(_ entries: [Token: ManualEntry]?, into layer: inout ManualLayer<Token>) {
                guard let entries else { return }
                for (token, entry) in entries where entry.scheduleID == id && entry.supersedes(layer.entry(for: token)) {
                    if trustPublishedUnblocks && !entry.isBlocked { continue }
                    layer.setScheduleIfNewer(entry, for: [token])
                }
            }
            restore(applications, into: &manual.applications)
            restore(categories, into: &manual.categories)
            restore(webDomains, into: &manual.webDomains)
            restore(customDomains, into: &manual.customDomains)
            if clearsPriorUnblocks == true { manual.clearScheduleUnblocks(for: id) }
            if target == nil { manual.retireSchedule(id) }
        }
    }

    func recoverSchedule(in store: any SharedStoreProviding, screenTime: any ScreenTimeProviding) throws -> Bool {
        guard let edit = try schedule.read() else { return false }
        let applied = try apply(edit, in: store, screenTime: screenTime)
        guard schedule.clear() else {
            if applied { _ = screenTime.reconcile() }
            throw ScheduleRegistrationError.storageUnavailable
        }
        return applied
    }

    private func apply(_ edit: ScheduleEdit, in store: any SharedStoreProviding, screenTime: any ScreenTimeProviding) throws -> Bool {
        let reader = ModelContext(container)
        let id = edit.id
        let query = FetchDescriptor<BlockSchedule>(predicate: #Predicate { $0.id == id })
        let current: BlockSchedule?
        let main: SelectionConstraint
        do {
            current = try reader.fetch(query).first
            main = try SelectionConstraint(in: reader)
        } catch {
            throw ScheduleRegistrationError.storageUnavailable
        }
        var schedules = store.loadSchedules()
        var alreadyPublished = false
        if let target = edit.target {
            guard let current, current.isEnabled == target.isEnabled, current.hasSameRules(as: target), !main.needsSync(current) else {
                return false
            }
            if let published = schedules.first(where: { $0.id == id }), published.isEnabled == target.isEnabled,
                published.activatedAt == target.activatedAt, published.startsAfter == target.startsAfter, current.hasSameRules(as: published)
            {
                alreadyPublished = true
            }
        } else if current != nil {
            return false
        }

        if store.loadManualBlockState() == nil, !screenTime.reconcile() { throw ScheduleRegistrationError.storageUnavailable }
        guard let saved = store.loadManualBlockState() else { throw ScheduleRegistrationError.storageUnavailable }
        var manual = saved
        edit.restore(into: &manual, alreadyPublished: alreadyPublished)
        if manual != saved { store.saveManualBlockState(manual) }
        if !alreadyPublished {
            schedules.removeAll { $0.id == id }
            if let target = edit.target { schedules.append(target) }
            store.saveSchedules(schedules)
        }
        return true
    }
}

extension ManualBlockState {
    fileprivate func hasActions(from schedule: UUID) -> Bool {
        applications.scheduleEntries[schedule] != nil || webDomains.scheduleEntries[schedule] != nil
            || categories.scheduleEntries[schedule] != nil || customDomains.scheduleEntries[schedule] != nil
    }
}

extension SharedStoreProviding {
    @MainActor
    func selectionForEdit(
        in container: ModelContainer?, pendingEdits: PendingEdits?, screenTime: any ScreenTimeProviding
    ) throws -> SelectionConstraint? {
        guard !screenTime.isCheckingBlocks else { throw ScheduleRegistrationError.storageUnavailable }
        do {
            guard try pendingEdits?.hasPendingChanges != true else { throw ScheduleRegistrationError.storageUnavailable }
            guard let container else { return nil }
            let reader = ModelContext(container)
            let main = try SelectionConstraint(in: reader)
            let stale = try reader.fetch(FetchDescriptor<BlockSchedule>()).filter { main.needsSync($0) }
            let published = loadSchedules().filter { main.needsSync($0) }
            guard !stale.contains(where: \.isEnabled), !published.contains(where: { $0.isEnabled != false }) else {
                throw ScheduleRegistrationError.storageUnavailable
            }
            if !stale.isEmpty || !published.isEmpty, let manual = loadManualBlockState() {
                let ids = Set(stale.map(\.id)).union(published.map(\.id))
                guard !ids.contains(where: { manual.hasActions(from: $0) }) else { throw ScheduleRegistrationError.storageUnavailable }
            }
            return main
        } catch {
            screenTime.isCheckingBlocks = true
            throw ScheduleRegistrationError.storageUnavailable
        }
    }

    func preserving(_ schedule: ScheduleDTO, at date: Date) throws -> ManualBlockState {
        guard var manual = loadManualBlockState() else { throw ScheduleRegistrationError.storageUnavailable }
        ShieldResolver.materializeSchedule(schedule, into: &manual, at: date)
        return manual
    }
}
