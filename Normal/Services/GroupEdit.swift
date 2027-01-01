import FamilyControls
import Foundation
import SwiftData

struct GroupEdit: Codable {
    let id: UUID
    let block: GroupBlock?
    let timer: TimedUnblockDTO?
    let widget: WidgetGroupSelectionDTO?
    let deleting: Bool
    private let originalBlock: GroupBlock?
    private let originalTimer: TimedUnblockDTO?

    var changesRestrictions: Bool { originalBlock != block || originalTimer != timer }

    init(
        id: UUID, previous: GroupItems?, target: SelectionConstraint?,
        in store: any SharedStoreProviding, permanentUnblocks: @autoclosure () -> [ScheduleDTO], at now: Date
    ) throws {
        self.id = id
        let manual = store.loadManualBlockState()
        originalBlock = manual?.groupBlocks?[id]
        let timers = store.loadTimedUnblocks()
        let name = SharedConstants.groupTimedUnblockActivityName(for: id)
        originalTimer = timers.first { $0.activityName == name }
        deleting = target == nil
        guard let target else {
            block = nil
            timer = nil
            widget = nil
            return
        }

        let owned = manual?.editedBlock(
            id: id, previous: previous, target: target, timers: timers, permanentUnblocks: permanentUnblocks, at: now)
        block = owned
        timer = try originalTimer.flatMap { timer in
            guard timer.endDate > now else { return nil }
            return try timer.narrowed(to: target.selection, domains: target.effectiveCustomDomains, keepDeadline: owned?.added != nil)
        }
        widget =
            previous == nil
            ? nil
            : try WidgetGroupSelectionDTO(
                id: id, selectionData: target.selection.toData(), customDomains: target.customDomains)
    }

    func matchesSavedGroup(in container: ModelContainer) throws -> Bool {
        let id = id
        let query = FetchDescriptor<AppGroup>(predicate: #Predicate { $0.id == id })
        let saved = try ModelContext(container).fetch(query).first
        if deleting { return saved == nil }
        guard let saved, let widget else { return false }
        let selection = try FamilyActivitySelection.fromData(widget.selectionData)
        return saved.selection == selection && saved.customDomains == widget.customDomains
    }

    func apply(to store: any SharedStoreProviding, at now: Date, cancel: (UUID) -> Void) {
        if originalBlock != block, var manual = store.loadManualBlockState(), manual.groupBlocks?[id] == originalBlock {
            manual.groupBlocks?[id] = block
            if manual.groupBlocks?.isEmpty == true { manual.groupBlocks = nil }
            store.saveManualBlockState(manual)
        }
        let name = SharedConstants.groupTimedUnblockActivityName(for: id)
        let stored = store.findTimedUnblock(activityName: name)
        if let timer {
            if timer.endDate > now, stored == originalTimer, timer != stored { store.upsertTimedUnblock(timer) }
        } else if stored == nil || stored == originalTimer {
            cancel(id)
        }
        if deleting || widget != nil {
            var groups = store.loadWidgetGroupSelections().filter { $0.id != id }
            if let widget { groups.append(widget) }
            store.saveWidgetGroupSelections(groups)
        }
        if deleting {
            var statuses = store.loadWidgetBlockStatuses()
            statuses.removeValue(forKey: id.uuidString)
            store.saveWidgetBlockStatuses(statuses)
        }
    }
}

extension ManualBlockState {
    fileprivate func editedBlock(
        id: UUID, previous: GroupItems?, target: SelectionConstraint, timers: [TimedUnblockDTO], permanentUnblocks: () -> [ScheduleDTO], at now: Date
    ) -> GroupBlock? {
        guard let original = groupBlocks?[id] else { return nil }
        var block = original
        block.updateItems { $0.retain(selection: target.selection, domains: target.domains) }
        let paused = timers.contains {
            (!$0.isGroupUnblock || $0.id == id.uuidString) && $0.endDate > now && $0.effectiveStartDate > block.date
                && (try? FamilyActivitySelection.fromData($0.selectionData)) != nil
        }
        if paused, let previous {
            var added = GroupItems(target.selection, customDomains: target.effectiveCustomDomains)
            added.subtract(previous)
            guard !added.isEmpty else { return block.isEmpty ? nil : block }
            var eligibility = self
            eligibility.block(original.direct.selection, customDomains: Array(original.direct.domains), at: original.date)
            for schedule in permanentUnblocks() {
                ShieldResolver.materializeSchedule(schedule, into: &eligibility, at: now)
            }
            let resumes = [original.direct, original.added].compactMap { $0 }.contains {
                !eligibility.unreleased($0, since: block.date).isEmpty
            }
            guard resumes else { return block.isEmpty ? nil : block }
            added = unreleased(added, since: block.date, bySchedules: false)
            if let retained = block.added { added.formUnion(retained) }
            block.added = added.isEmpty ? nil : added
        }
        return block.isEmpty ? nil : block
    }

    private func unreleased(_ items: GroupItems, since date: Date, bySchedules: Bool = true) -> GroupItems {
        var kept = items
        kept.selection.applicationTokens = applications.unreleased(items.selection.applicationTokens, since: date, bySchedules: bySchedules)
        kept.selection.webDomainTokens = webDomains.unreleased(items.selection.webDomainTokens, since: date, bySchedules: bySchedules)
        kept.selection.categoryTokens = categories.unreleased(items.selection.categoryTokens, since: date, bySchedules: bySchedules)
        kept.domains = customDomains.unreleased(items.domains, since: date, bySchedules: bySchedules)
        return kept
    }
}

extension ManualLayer {
    fileprivate func unreleased(_ tokens: Set<Token>, since date: Date, bySchedules: Bool) -> Set<Token> {
        func released(_ entry: ManualEntry?) -> Bool {
            guard let entry else { return false }
            return !entry.isBlocked && entry.date > date
        }
        return tokens.filter { token in
            !released(entries[token]) && !(bySchedules && scheduleEntries.values.contains { released($0[token]) })
        }
    }
}

extension TimedUnblockService {
    func clearGroupTimersAfterRelease(of id: UUID) -> [String] {
        let blocks = sharedStore.loadManualBlockState()?.groupBlocks
        var stopped = clearStoredGroupTimer(groupId: id).map { [$0] } ?? []
        for timer in sharedStore.loadTimedUnblocks() where timer.isGroupUnblock && timer.customDomains.isEmpty {
            guard let groupID = UUID(uuidString: timer.id), blocks?[groupID]?.added == nil,
                (try? FamilyActivitySelection.fromData(timer.selectionData))?.isEmpty == true,
                let name = clearStoredGroupTimer(groupId: groupID)
            else { continue }
            stopped.append(name)
        }
        return stopped
    }

    func cancelGroup(
        groupId: UUID, screenTimeService: any ScreenTimeProviding,
        hasEditAccess: () -> Bool, commit: () throws -> Void = {}
    ) -> Bool {
        commitGroupEdit(
            id: groupId, previous: nil, target: nil, screenTimeService: screenTimeService,
            hasEditAccess: hasEditAccess, commit: commit)
    }

    func updateGroupSelection(
        groupId: UUID,
        selection: FamilyActivitySelection,
        customDomains: [String] = [],
        customDomainsEnabled: Bool = true,
        replacing previous: GroupItems? = nil,
        screenTimeService: any ScreenTimeProviding,
        hasEditAccess: () -> Bool,
        commit: () throws -> Void = {}
    ) -> Bool {
        let target = SelectionConstraint(
            selection: selection, customDomains: customDomains, customDomainsEnabled: customDomainsEnabled)
        return commitGroupEdit(
            id: groupId, previous: previous, target: target, screenTimeService: screenTimeService,
            hasEditAccess: hasEditAccess, commit: commit)
    }

    private func commitGroupEdit(
        id: UUID, previous: GroupItems?, target: SelectionConstraint?, screenTimeService: any ScreenTimeProviding,
        hasEditAccess: () -> Bool, commit: () throws -> Void
    ) -> Bool {
        guard !screenTimeService.isCheckingBlocks else { return false }
        var stopped: String?
        let saved = try? withLock {
            if let pendingEdits, (try? pendingEdits.hasPendingChanges) != false {
                screenTimeService.isCheckingBlocks = true
                return false
            }
            let now = self.now
            guard screenTimeService.reconcile(at: now), hasEditAccess() else { return false }
            let edit = try GroupEdit(id: id, previous: previous, target: target, in: sharedStore, permanentUnblocks: permanentUnblocks, at: now)
            let pending = edit.changesRestrictions ? pendingEdits?.group : nil
            try pending?.stage(edit)
            do {
                try commit()
            } catch {
                if pending?.clear() == false { screenTimeService.isCheckingBlocks = true }
                throw error
            }
            edit.apply(to: sharedStore, at: now) { stopped = clearStoredGroupTimer(groupId: $0) }
            guard screenTimeService.reconcile(at: now) else {
                if pending != nil { screenTimeService.isCheckingBlocks = true }
                return false
            }
            if pending?.clear() == false { screenTimeService.isCheckingBlocks = true }
            return true
        }
        if saved == true, let stopped { stopMonitoring(activityNames: [stopped]) }
        return saved == true
    }
}
