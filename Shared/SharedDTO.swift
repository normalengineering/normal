import FamilyControls
import Foundation

nonisolated struct WidgetGroupSelectionDTO: Codable, Equatable, Sendable, Identifiable {
    let id: UUID
    let selectionData: Data
    let customDomains: [String]
}

nonisolated struct TimedUnblockDTO: Codable, Equatable, Sendable, Identifiable {
    let id: String
    let instanceID: UUID?
    private(set) var selectionData: Data
    let storedEndDate: Date
    var endDate: Date {
        SharedConstants.timedUnblockDeadline(for: storedEndDate)
    }

    let activityName: String
    let isGroupUnblock: Bool
    let blockAllPreventsAppDelete: Bool?

    private var encodedCustomDomains: [String]?
    var customDomains: [String] {
        encodedCustomDomains ?? []
    }

    func replacingSelection(_ data: Data, domains: [String]) -> Self {
        var copy = self
        copy.selectionData = data
        copy.encodedCustomDomains = domains
        return copy
    }

    var startDate: Date?

    var liftsAppDeletion: Bool {
        !isGroupUnblock && blockAllPreventsAppDelete == true
    }

    private static let maxDuration: TimeInterval = 24 * 60 * 60

    var effectiveStartDate: Date {
        startDate ?? storedEndDate.addingTimeInterval(-Self.maxDuration)
    }

    private enum CodingKeys: String, CodingKey {
        case id, instanceID, selectionData, activityName, isGroupUnblock, blockAllPreventsAppDelete, encodedCustomDomains, startDate
        case storedEndDate = "endDate"
    }

    init(
        id: String,
        selectionData: Data,
        endDate: Date,
        activityName: String,
        isGroupUnblock: Bool,
        blockAllPreventsAppDelete: Bool? = nil,
        customDomains: [String]? = nil,
        startDate: Date? = nil,
        instanceID: UUID? = nil
    ) {
        self.id = id
        self.instanceID = instanceID
        self.selectionData = selectionData
        storedEndDate = endDate
        self.activityName = activityName
        self.isGroupUnblock = isGroupUnblock
        self.blockAllPreventsAppDelete = blockAllPreventsAppDelete
        encodedCustomDomains = customDomains
        self.startDate = startDate
    }
}

nonisolated struct ScheduleDTO: Codable, Equatable, Sendable, Identifiable {
    let id: UUID
    let name: String
    let selectionData: Data
    let startHour: Int
    let startMinute: Int
    let durationMinutes: Int
    let weekdays: Set<Int>
    let shouldBlock: Bool
    let isTimed: Bool
    let isEnabled: Bool?
    private(set) var activatedAt: Date?
    private(set) var startsAfter: Date?
    var pendingUnblockID: UUID?

    private let encodedCustomDomains: [String]?
    var customDomains: [String] {
        encodedCustomDomains ?? []
    }

    init(
        id: UUID,
        name: String,
        selectionData: Data,
        startHour: Int,
        startMinute: Int,
        durationMinutes: Int,
        weekdays: Set<Int>,
        shouldBlock: Bool,
        isTimed: Bool,
        customDomains: [String]? = nil,
        isEnabled: Bool? = nil,
        activatedAt: Date? = nil,
        startsAfter: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.selectionData = selectionData
        self.startHour = startHour
        self.startMinute = startMinute
        self.durationMinutes = durationMinutes
        self.weekdays = weekdays
        self.shouldBlock = shouldBlock
        self.isTimed = isTimed
        encodedCustomDomains = customDomains
        self.isEnabled = isEnabled
        self.activatedAt = activatedAt
        self.startsAfter = startsAfter
    }
}

nonisolated extension ScheduleDTO {
    func isEffectivelyEnabled(monitoredActivities: Set<String>) -> Bool {
        isEnabled ?? monitoredActivities.contains(SharedConstants.scheduleActivityName(for: id))
    }

    func isActive(at date: Date, calendar: Calendar = .current) -> Bool {
        activeWindowStart(at: date, calendar: calendar) != nil
    }

    mutating func recoverUndatedOverride(
        at migration: Date, startingActivity: String?, confirmed: ScheduleDTO?, now: Date, calendar: Calendar = .current
    ) -> Bool {
        guard isEnabled == nil, activatedAt == nil else { return false }
        if let confirmed, let start = confirmed.activatedAt {
            var restored = self
            restored.activatedAt = start
            restored.startsAfter = nil
            if restored == confirmed {
                self = restored
                return true
            }
        }
        if startingActivity == SharedConstants.scheduleActivityName(for: id),
            let start = latestStart(atOrBefore: now, calendar: calendar), start <= migration,
            isActive(at: now, calendar: calendar) || (!isTimed && calendar.isDate(start, inSameDayAs: now))
        {
            activatedAt = start
            startsAfter = nil
        } else {
            guard startsAfter == nil else { return false }
            startsAfter = migration
        }
        return true
    }

    func hasStartedTimedUnblock(at date: Date, calendar: Calendar = .current) -> Bool {
        guard isTimed, !shouldBlock else { return false }
        if isActive(at: date, calendar: calendar) { return true }
        guard let activatedAt, let start = latestStart(atOrBefore: date, calendar: calendar) else { return false }
        return start >= activatedAt
    }

    func activeWindowStart(at date: Date, calendar: Calendar = .current) -> Date? {
        ScheduleWindow.start(
            containing: date,
            startHour: startHour,
            startMinute: startMinute,
            durationMinutes: durationMinutes,
            weekdays: weekdays,
            calendar: calendar
        )
    }

    func latestStart(atOrBefore date: Date, calendar: Calendar = .current) -> Date? {
        ScheduleWindow.latestStart(
            atOrBefore: date,
            startHour: startHour,
            startMinute: startMinute,
            weekdays: weekdays,
            calendar: calendar
        )
    }
}

nonisolated extension FamilyActivitySelection {
    func toData() throws -> Data {
        try PropertyListEncoder().encode(self)
    }

    static func fromData(_ data: Data) throws -> FamilyActivitySelection {
        try PropertyListDecoder().decode(FamilyActivitySelection.self, from: data)
    }

    var isEmpty: Bool {
        applicationTokens.isEmpty
            && webDomainTokens.isEmpty
            && categoryTokens.isEmpty
    }

    func intersection(_ other: FamilyActivitySelection) -> FamilyActivitySelection {
        var result = self
        result.applicationTokens.formIntersection(other.applicationTokens)
        result.webDomainTokens.formIntersection(other.webDomainTokens)
        result.categoryTokens.formIntersection(other.categoryTokens)
        return result
    }

    func union(_ other: FamilyActivitySelection) -> FamilyActivitySelection {
        var merged = self
        merged.applicationTokens.formUnion(other.applicationTokens)
        merged.webDomainTokens.formUnion(other.webDomainTokens)
        merged.categoryTokens.formUnion(other.categoryTokens)
        return merged
    }

    func subtracting(_ other: FamilyActivitySelection) -> FamilyActivitySelection {
        var result = self
        result.applicationTokens.subtract(other.applicationTokens)
        result.webDomainTokens.subtract(other.webDomainTokens)
        result.categoryTokens.subtract(other.categoryTokens)
        return result
    }
}

nonisolated enum ScheduleWindow {
    static func start(
        containing date: Date,
        startHour: Int,
        startMinute: Int,
        durationMinutes: Int,
        weekdays: Set<Int>,
        calendar: Calendar = .current
    ) -> Date? {
        let startOfToday = calendar.startOfDay(for: date)
        for dayOffset in [0, -1] {
            guard let day = calendar.date(byAdding: .day, value: dayOffset, to: startOfToday),
                let start = calendar.date(
                    bySettingHour: startHour, minute: startMinute, second: 0, of: day
                )
            else { continue }
            let end =
                end(
                    of: day,
                    startHour: startHour,
                    startMinute: startMinute,
                    durationMinutes: durationMinutes,
                    calendar: calendar
                ) ?? start.addingTimeInterval(TimeInterval(durationMinutes * 60))
            if weekdays.contains(calendar.component(.weekday, from: start)),
                date >= start, date < end
            {
                return start
            }
        }
        return nil
    }

    static func latestStart(
        atOrBefore date: Date,
        startHour: Int,
        startMinute: Int,
        weekdays: Set<Int>,
        calendar: Calendar = .current
    ) -> Date? {
        let startOfToday = calendar.startOfDay(for: date)
        for dayOffset in 0...7 {
            guard let day = calendar.date(byAdding: .day, value: -dayOffset, to: startOfToday),
                let start = calendar.date(bySettingHour: startHour, minute: startMinute, second: 0, of: day)
            else { continue }
            if start <= date, weekdays.contains(calendar.component(.weekday, from: start)) {
                return start
            }
        }
        return nil
    }

    private static func end(
        of day: Date,
        startHour: Int,
        startMinute: Int,
        durationMinutes: Int,
        calendar: Calendar
    ) -> Date? {
        let endMinute = startHour * 60 + startMinute + durationMinutes
        guard let endDay = calendar.date(byAdding: .day, value: endMinute / 1440, to: day) else { return nil }
        return calendar.date(
            bySettingHour: endMinute % 1440 / 60,
            minute: endMinute % 60,
            second: 0,
            of: endDay
        )
    }
}
