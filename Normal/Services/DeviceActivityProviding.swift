import DeviceActivity
import Foundation

extension DeviceActivityProviding {
    @discardableResult
    func syncHeartbeat(sharedStore: any SharedStoreProviding, at date: Date) -> Bool {
        let name = DeviceActivityName(SharedConstants.reblockHeartbeatActivityName)
        let monitored = monitoredActivityNames
        let dailyLimitsNeeded =
            monitored.contains(SharedConstants.usageLimitsActivityName)
            || DailyLimitMonitoring.eventSpecs(
                for: sharedStore.loadUsageLimits(),
                period: sharedStore.usagePeriod,
                on: date
            ).contains(where: \.isArmable)
        let needed =
            sharedStore.loadSchedules().contains { $0.isEffectivelyEnabled(monitoredActivities: monitored) }
            || dailyLimitsNeeded
            || !sharedStore.loadTimedUnblocks().isEmpty
        if needed { return (try? ensureHeartbeat()) != nil }
        if registeredSchedule(for: name) != nil || monitored.contains(name.rawValue) {
            stopMonitoring([name])
        }
        return false
    }

    func ensureHeartbeat() throws {
        let name = DeviceActivityName(SharedConstants.reblockHeartbeatActivityName)
        let heartbeat = DeviceActivityScheduleFactory.heartbeat()
        guard registeredSchedule(for: name)?.hasSameWindow(as: heartbeat) != true else { return }
        try startMonitoring(name, during: heartbeat, events: [:])
    }
}
