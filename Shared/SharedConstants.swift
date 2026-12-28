import Foundation

nonisolated enum SharedConstants {
    static let appGroupID = "group.com.normalengineering.block"

    nonisolated enum DefaultsKey {
        static let timedUnblocks = "timedUnblocks_v1"
        static let schedules = "schedules_v1"
        static let scheduleOverride = "scheduleOverride_v1"
        static let scheduleOverrideSince = "scheduleOverrideSince_v1"
        static let customDomainsEnabled = "customDomainsEnabled_v1"
        static let adultContentEnabled = "adultContentEnabled_v1"
        static let hideBlockedAppsEnabled = "hideBlockedAppsEnabled_v1"
        static let widgetGroups = "widgetGroups_v1"
        static let widgetGroupSelections = "widgetGroupSelections_v1"
        static let widgetKeyTypes = "widgetKeyTypes_v1"
        static let widgetBlockStatuses = "widgetBlockStatuses_v1"
        static let widgetUnblockDurations = "widgetUnblockDurations_v1"
        static let usageLimits = "usageLimits_v1"
        static let usageDayState = "usageDayState_v1"
        static let usageRegistration = "usageRegistration_v1"
        static let usageLimitsIntervalStart = "usageLimitsIntervalStart_v1"
        static let usageLimitsRegisteredAt = "usageLimitsRegisteredAt_v1"
        static let usageLimitConfig = "usageLimitConfig_v1"
        static let manualBlockState = "manualBlockState_v1"
    }

    static let mainTimedUnblockActivityName = "timedUnblock_main"
    private static let groupTimedUnblockActivityPrefix = "timedUnblock_group_"

    static func timedUnblockDeadline(for endDate: Date) -> Date {
        Date(timeIntervalSinceReferenceDate: endDate.timeIntervalSinceReferenceDate.rounded(.down))
    }

    static func groupTimedUnblockActivityName(for groupId: UUID) -> String {
        groupTimedUnblockActivityPrefix + groupId.uuidString
    }

    static func isTimedUnblockActivity(_ name: String) -> Bool {
        name == mainTimedUnblockActivityName || name.hasPrefix(groupTimedUnblockActivityPrefix)
    }

    private static let scheduleActivityPrefix = "schedule_"

    static func scheduleActivityName(for id: UUID) -> String {
        scheduleActivityPrefix + id.uuidString
    }

    static func isScheduleActivity(_ name: String) -> Bool {
        name.hasPrefix(scheduleActivityPrefix)
    }

    static let usageLimitsActivityName = "usageLimits_daily"

    static let reblockHeartbeatActivityName = "reblockHeartbeat"

    static let usageLimitWarningMinutes = 3

    private static let usageEventPrefix = "usage_"

    static func usageLimitEventName(for id: UUID) -> String {
        usageEventPrefix + id.uuidString
    }

    static func usageLimitID(fromEventName name: String) -> UUID? {
        guard name.hasPrefix(usageEventPrefix) else { return nil }
        return UUID(uuidString: String(name.dropFirst(usageEventPrefix.count)))
    }
}

nonisolated enum WidgetBlockStatus: String, Sendable {
    case blocked
    case partial
    case unblocked
}
