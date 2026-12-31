import FamilyControls
import Foundation
import ManagedSettings

nonisolated struct ManualEntry: Codable, Equatable {
    let isBlocked: Bool
    let date: Date
    var scheduleID: UUID?
    var inferredFromLegacyUnblock: Bool?

    func supersedes(_ other: ManualEntry) -> Bool {
        date > other.date || (date == other.date && isBlocked)
    }
}

nonisolated struct ManualLayer<Token: Hashable & Codable>: Codable, Equatable {
    private struct StoredEntry: Codable {
        let token: Token
        let entry: ManualEntry
    }

    private enum CodingKeys: String, CodingKey {
        case baseline
        case entries
        case scheduleEntries
    }

    private(set) var baseline = ManualEntry(isBlocked: false, date: .distantPast)
    private(set) var entries: [Token: ManualEntry] = [:]
    private(set) var scheduleEntries: [UUID?: [Token: ManualEntry]] = [:]

    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        baseline = try container.decode(ManualEntry.self, forKey: .baseline)
        let stored = try container.decode([StoredEntry].self, forKey: .entries)
        entries = Dictionary(stored.map { ($0.token, $0.entry) }, uniquingKeysWith: { _, latest in latest })
        let storedSchedule = try container.decodeIfPresent([StoredEntry].self, forKey: .scheduleEntries) ?? []
        for stored in storedSchedule {
            setScheduleIfNewer(stored.entry, for: [stored.token])
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(baseline, forKey: .baseline)
        try container.encode(entries.map { StoredEntry(token: $0.key, entry: $0.value) }, forKey: .entries)
        if !scheduleEntries.isEmpty {
            try container.encode(
                scheduleEntries.values.flatMap { group in
                    group.map { StoredEntry(token: $0.key, entry: $0.value) }
                },
                forKey: .scheduleEntries
            )
        }
    }

    var blockedTokens: Set<Token> {
        Set(entries.filter(\.value.isBlocked).keys)
    }

    func entry(for token: Token) -> ManualEntry {
        entries[token] ?? baseline
    }

    mutating func set(_ tokens: some Sequence<Token>, blocked: Bool, at date: Date) {
        let next = ManualEntry(isBlocked: blocked, date: date)
        let updated = Set(tokens)
        for token in updated {
            entries[token] = next
        }
        discardScheduleEntries { token, entry in
            updated.contains(token) && next.supersedes(entry)
        }
    }

    mutating func setScheduleIfNewer(_ next: ManualEntry, for tokens: some Sequence<Token>) {
        for token in tokens {
            if let current = scheduleEntries[next.scheduleID]?[token], !next.supersedes(current) { continue }
            scheduleEntries[next.scheduleID, default: [:]][token] = next
        }
    }

    func hasLegacyBaseline(at date: Date?) -> Bool {
        baseline.date == date && baseline.inferredFromLegacyUnblock != false
    }

    mutating func clearMigrationBaseline(at migration: Date) {
        if hasLegacyBaseline(at: migration) {
            baseline = ManualEntry(isBlocked: false, date: .distantPast)
        }
    }

    mutating func inferLegacyBlocks(_ tokens: Set<Token>) {
        for token in tokens where entries[token] == nil {
            entries[token] = ManualEntry(isBlocked: true, date: .distantPast, inferredFromLegacyUnblock: true)
        }
    }

    mutating func reconcileLegacyBlocks(in selection: Set<Token>, confirm: Bool) {
        for (token, entry) in entries where entry.inferredFromLegacyUnblock == true {
            if !selection.contains(token) {
                entries.removeValue(forKey: token)
            } else if confirm {
                entries[token]?.inferredFromLegacyUnblock = nil
            }
        }
    }

    mutating func discardSchedules(_ ids: Set<UUID>) {
        for id in ids { scheduleEntries[id] = nil }
    }

    mutating func retireSchedule(_ id: UUID) {
        guard let retired = scheduleEntries.removeValue(forKey: id) else { return }
        for (token, var entry) in retired {
            entry.scheduleID = nil
            setScheduleIfNewer(entry, for: [token])
        }
    }

    mutating func clearScheduleUnblocks(for id: UUID) {
        discardScheduleEntries { _, entry in
            !entry.isBlocked && entry.scheduleID == id
        }
    }

    private mutating func discardScheduleEntries(where discard: (Token, ManualEntry) -> Bool) {
        scheduleEntries = scheduleEntries.compactMapValues { group in
            let kept = group.filter { !discard($0.key, $0.value) }
            return kept.isEmpty ? nil : kept
        }
    }

    mutating func reset(blocking tokens: some Sequence<Token>, baseline: ManualEntry) {
        self.baseline = baseline
        entries = [:]
        scheduleEntries = [:]
        set(tokens, blocked: true, at: baseline.date)
    }

    mutating func unblockAll(at date: Date, matching original: Self) {
        if baseline == original.baseline {
            baseline = ManualEntry(isBlocked: false, date: date, inferredFromLegacyUnblock: false)
        }
        entries = entries.filter { token, entry in
            let saved = original.entries[token]
            return saved?.date != entry.date || saved?.isBlocked != entry.isBlocked
        }
        discardScheduleEntries { token, entry in
            original.scheduleEntries[entry.scheduleID]?[token] == entry
        }
    }

    mutating func retain(_ tokens: Set<Token>, through date: Date, keepManualBlocks: Bool = true) {
        entries = entries.filter { token, entry in
            entry.date > date || (tokens.contains(token) && (keepManualBlocks || !entry.isBlocked))
        }
        discardScheduleEntries { token, entry in entry.date <= date && !tokens.contains(token) }
    }

    mutating func inheritBlockAll(_ tokens: Set<Token>, through date: Date) {
        guard !tokens.isEmpty, baseline.date <= date else { return }
        let inherited = tokens.filter { entry(for: $0).date <= date }
        set(inherited, blocked: true, at: baseline.date)
    }

    mutating func normalizeStoredDomains() where Token == String {
        func normalized(_ claims: [String: ManualEntry]) -> [String: ManualEntry] {
            guard claims.keys.contains(where: { $0.hasPrefix("www.") }) else { return claims }
            return Dictionary(claims.map { (DomainNormalizer.normalize($0.key) ?? $0.key, $0.value) }) {
                $0.supersedes($1) ? $0 : $1
            }
        }
        entries = normalized(entries)
        scheduleEntries = scheduleEntries.mapValues(normalized)
    }
}

nonisolated struct TimerCorrection: Codable, Equatable {
    let instanceID: UUID?
    let originalStart: Date?
    let deadline: Date
    let correctedStart: Date

    static func active(for timers: [TimedUnblockDTO], saved: ManualBlockState?, at date: Date) -> [String: Self]? {
        guard saved == nil || saved?.correctedTimers != nil else { return nil }
        var active: [String: Self] = [:]
        for timer in timers where timer.endDate > date {
            if saved == nil, timer.effectiveStartDate >= date {
                active[timer.id] = Self(
                    instanceID: timer.instanceID, originalStart: timer.startDate, deadline: timer.storedEndDate,
                    correctedStart: ShieldResolver.lastLegacyInstant(before: date)
                )
            } else if let correction = saved?.correctedTimers?[timer.id], correction.matches(timer) {
                active[timer.id] = correction
            }
        }
        return active.isEmpty ? nil : active
    }

    static func applying(_ corrections: [String: Self]?, to timers: [TimedUnblockDTO]) -> [TimedUnblockDTO] {
        guard let corrections else { return timers }
        return timers.map { timer in
            guard let correction = corrections[timer.id], correction.matches(timer) else { return timer }
            var restored = timer
            restored.startDate = correction.correctedStart
            return restored
        }
    }

    static func original(_ timer: TimedUnblockDTO, in state: ManualBlockState?) -> TimedUnblockDTO {
        guard let correction = state?.correctedTimers?[timer.id], correction.matches(timer) else { return timer }
        var original = timer
        original.startDate = correction.originalStart
        return original
    }

    private func matches(_ timer: TimedUnblockDTO) -> Bool {
        instanceID == timer.instanceID && deadline == timer.storedEndDate
            && (timer.startDate == originalStart || timer.startDate == correctedStart)
    }
}

nonisolated struct ManualBlockState: Codable, Equatable {
    var applications = ManualLayer<ApplicationToken>()
    var webDomains = ManualLayer<WebDomainToken>()
    var categories = ManualLayer<ActivityCategoryToken>()
    var customDomains = ManualLayer<String>()
    var groupBlocks: [UUID: GroupBlock]?
    var correctedTimers: [String: TimerCorrection]?
    var appDeletionBlocked: ManualEntry?
    var appDeletionOwnedByBlockAll: Bool?
    var migratedAt: Date?
    var confirmedScheduleStarts: [UUID: ScheduleDTO]?

    mutating func blockAll(
        _ selection: FamilyActivitySelection, customDomains domains: [String], at date: Date, inferredFromLegacyUnblock: Bool = false
    ) {
        groupBlocks = nil
        let baseline = ManualEntry(isBlocked: false, date: date, inferredFromLegacyUnblock: inferredFromLegacyUnblock)
        applications.reset(blocking: selection.applicationTokens, baseline: baseline)
        webDomains.reset(blocking: selection.webDomainTokens, baseline: baseline)
        categories.reset(blocking: selection.categoryTokens, baseline: baseline)
        customDomains.reset(blocking: domains.compactMap(DomainNormalizer.normalize), baseline: baseline)
    }

    mutating func setAppDeletionBlocked(_ blocked: Bool, ownedByBlockAll: Bool = false, at date: Date) {
        if blocked, ownedByBlockAll, appDeletionBlocked?.isBlocked == true, appDeletionOwnedByBlockAll != true {
            return
        }
        appDeletionBlocked = ManualEntry(isBlocked: blocked, date: date)
        appDeletionOwnedByBlockAll = blocked ? ownedByBlockAll : nil
    }

    mutating func clearBlockAllOwnedAppDeletion(at date: Date) {
        guard appDeletionBlocked?.isBlocked == true, appDeletionOwnedByBlockAll == true else { return }
        appDeletionBlocked = ManualEntry(isBlocked: false, date: date)
        appDeletionOwnedByBlockAll = nil
    }

    mutating func unblockAll(at date: Date) {
        blockAll(FamilyActivitySelection(), customDomains: [], at: date)
    }

    mutating func unblockAll(at date: Date, matching original: Self) {
        groupBlocks = groupBlocks?.filter { original.groupBlocks?[$0.key] != $0.value }
        if groupBlocks?.isEmpty == true { groupBlocks = nil }
        applications.unblockAll(at: date, matching: original.applications)
        webDomains.unblockAll(at: date, matching: original.webDomains)
        categories.unblockAll(at: date, matching: original.categories)
        customDomains.unblockAll(at: date, matching: original.customDomains)
    }

    mutating func block(_ selection: FamilyActivitySelection, customDomains domains: [String], at date: Date) {
        set(selection, customDomains: domains, blocked: true, at: date)
    }

    mutating func unblock(_ selection: FamilyActivitySelection, customDomains domains: [String], at date: Date) {
        let released = GroupItems(selection, customDomains: domains)
        updateGroupItems { $0.subtract(released) }
        set(selection, customDomains: domains, blocked: false, at: date)
    }

    mutating func retireSchedule(_ id: UUID) {
        applications.retireSchedule(id)
        webDomains.retireSchedule(id)
        categories.retireSchedule(id)
        customDomains.retireSchedule(id)
    }

    mutating func clearScheduleUnblocks(for id: UUID) {
        applications.clearScheduleUnblocks(for: id)
        webDomains.clearScheduleUnblocks(for: id)
        categories.clearScheduleUnblocks(for: id)
        customDomains.clearScheduleUnblocks(for: id)
    }

    private mutating func set(
        _ selection: FamilyActivitySelection,
        customDomains domains: [String],
        blocked: Bool,
        at date: Date
    ) {
        applications.set(selection.applicationTokens, blocked: blocked, at: date)
        webDomains.set(selection.webDomainTokens, blocked: blocked, at: date)
        categories.set(selection.categoryTokens, blocked: blocked, at: date)
        customDomains.set(domains.compactMap(DomainNormalizer.normalize), blocked: blocked, at: date)
    }
}

nonisolated struct ShieldPlan: Equatable {
    var applications: Set<ApplicationToken> = []
    var webDomains: Set<WebDomainToken> = []
    var categories: Set<ActivityCategoryToken> = []
    var customDomains: Set<String> = []
    var blocksAdultContent = false
    var hiddenApplications: Set<ApplicationToken> = []
    var denyAppRemoval: Bool?

    var selection: FamilyActivitySelection {
        var selection = FamilyActivitySelection()
        selection.applicationTokens = applications
        selection.webDomainTokens = webDomains
        selection.categoryTokens = categories
        return selection
    }

    mutating func formUnion(_ selection: FamilyActivitySelection, customDomains domains: [String]) {
        applications.formUnion(selection.applicationTokens)
        webDomains.formUnion(selection.webDomainTokens)
        categories.formUnion(selection.categoryTokens)
        customDomains.formUnion(domains.compactMap(DomainNormalizer.normalize))
    }

    func widgetBlockStatus(
        for selection: FamilyActivitySelection,
        customDomains domains: [String]
    ) -> WidgetBlockStatus {
        let targetDomains = Set(domains.compactMap(DomainNormalizer.normalize))
        let disjoint =
            selection.applicationTokens.isDisjoint(with: applications)
            && selection.webDomainTokens.isDisjoint(with: webDomains)
            && selection.categoryTokens.isDisjoint(with: categories)
            && targetDomains.isDisjoint(with: customDomains)
        if disjoint {
            return .unblocked
        }
        let subset =
            selection.applicationTokens.isSubset(of: applications)
            && selection.webDomainTokens.isSubset(of: webDomains)
            && selection.categoryTokens.isSubset(of: categories)
            && targetDomains.isSubset(of: customDomains)
        return subset ? .blocked : .partial
    }
}

nonisolated enum ShieldResolver {
    private struct Claim {
        let date: Date
        let isBlocked: Bool
        let timedUnblockID: String?
        var isTimedUnblock: Bool { timedUnblockID != nil }
        let coversEverything: Bool
        let selection: FamilyActivitySelection
        let customDomains: Set<String>
    }

    static func plan(
        manual: ManualBlockState,
        enabledSchedules: [ScheduleDTO],
        timedUnblocks: [TimedUnblockDTO],
        customDomainsEnabled: Bool,
        adultContentEnabled: Bool = false,
        hideBlockedAppsEnabled: Bool = false,
        at date: Date,
        calendar: Calendar = .current
    ) -> ShieldPlan {
        let breaks = timedUnblocks.compactMap { claim(for: $0, at: date) }
        let claims =
            enabledSchedules.compactMap {
                claim(for: $0, migratedAt: manual.migratedAt, at: date, calendar: calendar)
            } + breaks

        var manual = manual
        if let blocks = manual.groupBlocks {
            for (id, block) in blocks.sorted(by: { $0.value.date < $1.value.date }) {
                var items = block.direct
                if var added = block.added, !breaks.contains(where: { $0.coversEverything || $0.timedUnblockID == id.uuidString }) {
                    for timer in breaks {
                        added.selection = added.selection.subtracting(timer.selection)
                        added.domains.subtract(timer.customDomains)
                    }
                    items.formUnion(added)
                }
                manual.block(items.selection, customDomains: Array(items.domains), at: block.date)
            }
        }

        var plan = ShieldPlan()
        plan.applications = resolve(manual.applications, claims, \.selection.applicationTokens)
        plan.webDomains = resolve(manual.webDomains, claims, \.selection.webDomainTokens)
        plan.categories = resolve(manual.categories, claims, \.selection.categoryTokens)
        if customDomainsEnabled {
            plan.customDomains = resolve(manual.customDomains, claims, \.customDomains)
        }
        plan.blocksAdultContent = adultContentEnabled
        if hideBlockedAppsEnabled {
            plan.hiddenApplications = plan.applications
        }
        plan.denyAppRemoval = appDeletionBlocked(manual: manual, timedUnblocks: timedUnblocks, at: date)
        return plan
    }

    static func lastLegacyInstant(before migration: Date) -> Date {
        Date(timeIntervalSinceReferenceDate: migration.timeIntervalSinceReferenceDate.nextDown)
    }

    static func migratedManualState(
        shielded current: ShieldPlan,
        enabledSchedules: [ScheduleDTO],
        timedUnblocks: [TimedUnblockDTO],
        scheduleOverrideActive: Bool,
        scheduleOverrideSince: Date?,
        at date: Date
    ) -> ManualBlockState {
        var restored = ShieldPlan()
        for unblock in timedUnblocks {
            let selection =
                (try? FamilyActivitySelection.fromData(unblock.selectionData)) ?? FamilyActivitySelection()
            restored.formUnion(selection, customDomains: unblock.customDomains)
        }
        var repaired = ShieldPlan()
        if !scheduleOverrideActive {
            var scheduleBlocked = ShieldPlan()
            for schedule in enabledSchedules {
                guard let selection = try? FamilyActivitySelection.fromData(schedule.selectionData) else { continue }
                if schedule.shouldBlock {
                    scheduleBlocked.formUnion(selection, customDomains: schedule.customDomains)
                } else if schedule.isTimed {
                    repaired.formUnion(selection, customDomains: schedule.customDomains)
                }
            }
            repaired.applications.subtract(scheduleBlocked.applications)
            repaired.webDomains.subtract(scheduleBlocked.webDomains)
            repaired.categories.subtract(scheduleBlocked.categories)
            repaired.customDomains.subtract(scheduleBlocked.customDomains)
        }
        restored.applications.subtract(current.applications)
        restored.webDomains.subtract(current.webDomains)
        restored.categories.subtract(current.categories)

        var state = ManualBlockState()
        state.migratedAt = date
        let shieldedSince = scheduleOverrideActive ? (scheduleOverrideSince ?? date) : .distantPast
        state.blockAll(
            current.selection, customDomains: Array(current.customDomains), at: shieldedSince,
            inferredFromLegacyUnblock: scheduleOverrideActive
        )
        let shieldedDomains = state.customDomains.blockedTokens
        restored.customDomains.subtract(shieldedDomains)

        func restoreBlock(_ selection: FamilyActivitySelection, normalizedDomains: Set<String>, at date: Date) {
            state.block(selection, customDomains: [], at: date)
            state.customDomains.set(normalizedDomains, blocked: true, at: date)
        }

        restoreBlock(restored.selection, normalizedDomains: restored.customDomains, at: .distantPast)
        if shieldedSince >= date {
            restoreBlock(current.selection, normalizedDomains: shieldedDomains, at: lastLegacyInstant(before: date))
        }
        for unblock in timedUnblocks.sorted(by: { $0.endDate < $1.endDate }) {
            let observed = lastLegacyInstant(before: min(date, unblock.endDate))
            guard observed > shieldedSince, let timer = claim(for: unblock, at: observed) else { continue }
            var overlap = current.selection
            var domains = shieldedDomains
            if !timer.coversEverything {
                overlap.applicationTokens.formIntersection(timer.selection.applicationTokens)
                overlap.webDomainTokens.formIntersection(timer.selection.webDomainTokens)
                overlap.categoryTokens.formIntersection(timer.selection.categoryTokens)
                domains.formIntersection(timer.customDomains)
            }
            restoreBlock(overlap, normalizedDomains: domains, at: observed)
        }
        let mainUnblockLiftsAppDeletion = timedUnblocks.contains {
            !$0.isGroupUnblock && $0.blockAllPreventsAppDelete == true
        }
        if let deny = current.denyAppRemoval {
            state.setAppDeletionBlocked(deny || mainUnblockLiftsAppDeletion, at: deny ? date : .distantPast)
        } else if mainUnblockLiftsAppDeletion {
            state.setAppDeletionBlocked(true, at: .distantPast)
        }
        state.applications.inferLegacyBlocks(repaired.applications)
        state.webDomains.inferLegacyBlocks(repaired.webDomains)
        state.categories.inferLegacyBlocks(repaired.categories)
        state.customDomains.inferLegacyBlocks(repaired.customDomains)
        return state
    }

    private static func appDeletionBlocked(
        manual: ManualBlockState,
        timedUnblocks: [TimedUnblockDTO],
        at date: Date
    ) -> Bool? {
        let liftingUnblock = timedUnblocks.first {
            !$0.isGroupUnblock && $0.endDate > date && $0.blockAllPreventsAppDelete == true
        }
        guard let liftingUnblock else { return manual.appDeletionBlocked?.isBlocked }
        guard let entry = manual.appDeletionBlocked else { return false }
        return entry.date > liftingUnblock.effectiveStartDate ? entry.isBlocked : false
    }

    static func materializeSchedule(
        _ schedule: ScheduleDTO,
        into manual: inout ManualBlockState,
        at date: Date,
        calendar: Calendar = .current
    ) {
        guard let activeClaim = claim(for: schedule, migratedAt: manual.migratedAt, at: date, calendar: calendar)
        else { return }
        let entry = ManualEntry(isBlocked: activeClaim.isBlocked, date: activeClaim.date, scheduleID: schedule.id)
        manual.applications.setScheduleIfNewer(entry, for: activeClaim.selection.applicationTokens)
        manual.webDomains.setScheduleIfNewer(entry, for: activeClaim.selection.webDomainTokens)
        manual.categories.setScheduleIfNewer(entry, for: activeClaim.selection.categoryTokens)
        manual.customDomains.setScheduleIfNewer(entry, for: activeClaim.customDomains)
    }

    private static func claim(
        for schedule: ScheduleDTO,
        migratedAt: Date?,
        at date: Date,
        calendar: Calendar
    ) -> Claim? {
        let start =
            schedule.isTimed
            ? schedule.activeWindowStart(at: date, calendar: calendar)
            : schedule.latestStart(atOrBefore: date, calendar: calendar)
        guard let start else { return nil }
        if let startsAfter = schedule.startsAfter, start <= startsAfter { return nil }
        let activation = schedule.effectiveActivation(migratedAt: migratedAt)
        guard
            schedule.isTimed
                || (activation <= date
                    && start.addingTimeInterval(TimeInterval(schedule.durationMinutes * 60)) > activation),
            let selection = try? FamilyActivitySelection.fromData(schedule.selectionData)
        else { return nil }
        return Claim(
            date: max(start, schedule.activatedAt ?? start),
            isBlocked: schedule.shouldBlock,
            timedUnblockID: nil,
            coversEverything: false,
            selection: selection,
            customDomains: Set(schedule.customDomains.compactMap(DomainNormalizer.normalize))
        )
    }

    private static func claim(for unblock: TimedUnblockDTO, at date: Date) -> Claim? {
        guard unblock.endDate > date,
            let selection = try? FamilyActivitySelection.fromData(unblock.selectionData)
        else { return nil }
        return Claim(
            date: unblock.effectiveStartDate,
            isBlocked: false,
            timedUnblockID: unblock.id,
            coversEverything: !unblock.isGroupUnblock,
            selection: selection,
            customDomains: Set(unblock.customDomains.compactMap(DomainNormalizer.normalize))
        )
    }

    private static func resolve<Token: Hashable & Codable>(
        _ manual: ManualLayer<Token>,
        _ claims: [Claim],
        _ tokens: KeyPath<Claim, Set<Token>>
    ) -> Set<Token> {
        let preserved = manual.scheduleEntries.values.reduce(into: [Token: ManualEntry]()) { latest, group in
            latest.merge(group) { $0.supersedes($1) ? $0 : $1 }
        }
        var candidates = Set(manual.entries.keys)
        candidates.formUnion(preserved.keys)
        for claim in claims {
            candidates.formUnion(claim[keyPath: tokens])
        }
        return candidates.filter { token in
            let covering = claims.filter { $0.coversEverything || $0[keyPath: tokens].contains(token) }
            let timedUnblocks = covering.filter(\.isTimedUnblock)
            var winner = manual.entry(for: token)
            if timedUnblocks.isEmpty, let entry = preserved[token], entry.supersedes(winner) {
                winner = entry
            }
            for claim in timedUnblocks.isEmpty ? covering : timedUnblocks {
                let candidate = ManualEntry(isBlocked: claim.isBlocked, date: claim.date)
                if candidate.supersedes(winner) {
                    winner = candidate
                }
            }
            return winner.isBlocked
        }
    }
}

nonisolated extension ScheduleDTO {
    func effectiveActivation(migratedAt: Date?) -> Date {
        activatedAt ?? (isTimed ? nil : migratedAt) ?? .distantPast
    }
}
