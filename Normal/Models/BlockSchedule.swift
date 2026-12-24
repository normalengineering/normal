import FamilyControls
import Foundation
import SwiftData

@Model
final class BlockSchedule: Identifiable {
    @Attribute(.unique) var id: UUID

    var name: String
    var selection: FamilyActivitySelection
    var startHour: Int
    var startMinute: Int
    var durationMinutes: Int
    var weekdays: Set<Int>
    var shouldBlock: Bool
    var isTimed: Bool
    var isEnabled: Bool
    var sortIndex: Int = 0
    var customDomains: [String] = []

    var formattedStartTime: String {
        var components = DateComponents()
        components.hour = startHour
        components.minute = startMinute
        guard let date = Calendar.current.date(from: components) else {
            return "\(startHour):\(String(format: "%02d", startMinute))"
        }
        return date.formatted(date: .omitted, time: .shortened)
    }

    var formattedEndTime: String {
        let totalMinutes = startHour * 60 + startMinute + durationMinutes
        var components = DateComponents()
        components.hour = (totalMinutes / 60) % 24
        components.minute = totalMinutes % 60
        guard let date = Calendar.current.date(from: components) else {
            return ""
        }
        return date.formatted(date: .omitted, time: .shortened)
    }

    static let minimumDurationMinutes = 15

    var effectiveDurationMinutes: Int {
        max(durationMinutes, Self.minimumDurationMinutes)
    }

    var formattedDuration: String {
        DurationFormat.compact(minutes: durationMinutes)
    }

    var weekdayLabels: [String] {
        let symbols = Calendar.current.shortWeekdaySymbols
        return weekdays.sorted().compactMap { day in
            guard (1...7).contains(day) else { return nil }
            return symbols[day - 1]
        }
    }

    init(
        name: String,
        selection: FamilyActivitySelection,
        startHour: Int,
        startMinute: Int,
        durationMinutes: Int,
        weekdays: Set<Int>,
        shouldBlock: Bool = false,
        isTimed: Bool = true,
        isEnabled: Bool = false,
        sortIndex: Int = 0,
        customDomains: [String] = []
    ) {
        id = UUID()
        self.name = name
        self.selection = selection
        self.startHour = startHour
        self.startMinute = startMinute
        self.durationMinutes = durationMinutes
        self.weekdays = weekdays
        self.shouldBlock = shouldBlock
        self.isTimed = isTimed
        self.isEnabled = isEnabled
        self.sortIndex = sortIndex
        self.customDomains = customDomains
    }

    func duplicate(named name: String) -> BlockSchedule {
        BlockSchedule(
            name: name,
            selection: selection,
            startHour: startHour,
            startMinute: startMinute,
            durationMinutes: durationMinutes,
            weekdays: weekdays,
            shouldBlock: shouldBlock,
            isTimed: isTimed,
            isEnabled: false,
            customDomains: customDomains
        )
    }

    func isActive(at now: Date, calendar: Calendar = .current) -> Bool {
        activeWindowStart(at: now, calendar: calendar) != nil
    }

    func activeWindowStart(at now: Date, calendar: Calendar = .current) -> Date? {
        guard isEnabled else { return nil }
        return ScheduleWindow.start(
            containing: now,
            startHour: startHour,
            startMinute: startMinute,
            durationMinutes: effectiveDurationMinutes,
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

    func nextActivation(after now: Date, calendar: Calendar = .current) -> Date {
        guard let latest = latestStart(atOrBefore: now, calendar: calendar) else { return now }
        let cutoff = latest.addingTimeInterval(TimeInterval(effectiveDurationMinutes * 60))
        let next = latestStart(atOrBefore: cutoff, calendar: calendar) ?? latest
        return max(now, next > latest ? next : cutoff)
    }

    struct Snapshot {
        let name: String
        let selection: FamilyActivitySelection
        let startHour: Int
        let startMinute: Int
        let durationMinutes: Int
        let weekdays: Set<Int>
        let shouldBlock: Bool
        let isTimed: Bool
        let isEnabled: Bool
        let customDomains: [String]

        init(_ schedule: BlockSchedule) {
            name = schedule.name
            selection = schedule.selection
            startHour = schedule.startHour
            startMinute = schedule.startMinute
            durationMinutes = schedule.durationMinutes
            weekdays = schedule.weekdays
            shouldBlock = schedule.shouldBlock
            isTimed = schedule.isTimed
            isEnabled = schedule.isEnabled
            customDomains = schedule.customDomains
        }

        func restore(to schedule: BlockSchedule) {
            schedule.name = name
            schedule.selection = selection
            schedule.startHour = startHour
            schedule.startMinute = startMinute
            schedule.durationMinutes = durationMinutes
            schedule.weekdays = weekdays
            schedule.shouldBlock = shouldBlock
            schedule.isTimed = isTimed
            schedule.isEnabled = isEnabled
            schedule.customDomains = customDomains
        }
    }

    func hasSameTimingAndMode(as dto: ScheduleDTO) -> Bool {
        startHour == dto.startHour
            && startMinute == dto.startMinute
            && effectiveDurationMinutes == dto.durationMinutes
            && weekdays == dto.weekdays
            && shouldBlock == dto.shouldBlock
            && isTimed == dto.isTimed
    }

    func hasSameRules(
        as dto: ScheduleDTO,
        constrainedTo main: SelectionConstraint? = nil
    ) -> Bool {
        let previousSelection = try? FamilyActivitySelection.fromData(dto.selectionData)
        let effectiveSelection = main?.constrain(selection, previous: previousSelection) ?? selection
        let effectiveDomains = main?.intersect(customDomains) ?? customDomains
        return hasSameTimingAndMode(as: dto)
            && Set(effectiveDomains.compactMap(DomainNormalizer.normalize))
                == Set(dto.customDomains.compactMap(DomainNormalizer.normalize))
            && previousSelection == effectiveSelection
    }

    func toDTO(
        activatedAt: Date? = nil,
        constrainedTo main: SelectionConstraint? = nil,
        previousSelection: FamilyActivitySelection? = nil,
        confirmedRemovals: FamilyActivitySelection? = nil
    ) -> ScheduleDTO? {
        let effectiveSelection =
            main?.constrain(
                selection,
                previous: previousSelection,
                confirmedRemovals: confirmedRemovals
            ) ?? selection
        let effectiveDomains = main?.intersect(customDomains) ?? customDomains
        guard let data = try? effectiveSelection.toData() else { return nil }
        return ScheduleDTO(
            id: id,
            name: name,
            selectionData: data,
            startHour: startHour,
            startMinute: startMinute,
            durationMinutes: effectiveDurationMinutes,
            weekdays: weekdays,
            shouldBlock: shouldBlock,
            isTimed: isTimed,
            customDomains: effectiveDomains,
            isEnabled: isEnabled,
            activatedAt: activatedAt
        )
    }
}
