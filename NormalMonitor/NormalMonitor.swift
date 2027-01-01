import DeviceActivity
import FamilyControls
import Foundation
import ManagedSettings
import WidgetKit
import os

final class NormalMonitor: DeviceActivityMonitor {
    private enum Callback: String {
        case intervalDidStart, intervalDidEnd, eventDidReachThreshold, eventWillReachThresholdWarning
    }

    private let sharedStore = SharedStore()
    private let store = ManagedSettingsStore()
    private let limitStore = ManagedSettingsStore(named: .dailyLimits)

    private static let dailyLimitRepairs = OSAllocatedUnfairLock(initialState: 0)

    override func intervalDidStart(for activity: DeviceActivityName) {
        if activity.rawValue == SharedConstants.usageLimitsActivityName {
            sharedStore.resetUsageDayIfStale()
            sharedStore.saveUsageLimitsIntervalStart(.now)
            limitStore.syncDailyLimits(from: sharedStore)
        }
        let center = DeviceActivityCenter()
        repairDailyLimits(after: activity, center: center)
        reconcile(.intervalDidStart, activity: activity.rawValue, center: center)
    }

    override func intervalDidEnd(for activity: DeviceActivityName) {
        let center = DeviceActivityCenter()
        repairDailyLimits(after: activity, center: center)
        reconcile(.intervalDidEnd, activity: activity.rawValue, center: center)
    }

    override func eventDidReachThreshold(
        _ event: DeviceActivityEvent.Name,
        activity _: DeviceActivityName
    ) {
        sharedStore.enforceUsageThreshold(eventName: event.rawValue, apply: limitStore.applyDailyLimits)
        reconcile(.eventDidReachThreshold, activity: event.rawValue)
    }

    override func eventWillReachThresholdWarning(
        _ event: DeviceActivityEvent.Name,
        activity _: DeviceActivityName
    ) {
        if let limit = sharedStore.recordUsageCallback(.warning, eventName: event.rawValue) {
            CallbackLog.record("monitor usage limit \(limit.minutesPerDay) min: warning")
        }
        reconcile(.eventWillReachThresholdWarning, activity: event.rawValue)
    }

    private func repairDailyLimits(after activity: DeviceActivityName, center: DeviceActivityCenter) {
        guard activity.rawValue == SharedConstants.reblockHeartbeatActivityName else { return }
        Self.dailyLimitRepairs.withLock { $0 += 1 }
        defer { Self.dailyLimitRepairs.withLock { $0 -= 1 } }
        DailyLimitMonitoring.repairOnHeartbeat(activity, center: center, store: sharedStore)
    }

    private func reconcile(
        _ callback: Callback,
        activity: String,
        center: DeviceActivityCenter = DeviceActivityCenter()
    ) {
        guard Self.dailyLimitRepairs.withLock({ $0 }) == 0 else {
            CallbackLog.record("monitor \(callback.rawValue) \(label(for: activity)): skipped while daily limits are re-registered")
            return
        }
        let before = store.currentShields()
        let widgetBefore = sharedStore.widgetTimelineState
        guard
            let plan = ShieldReconciler.reconcile(
                notifyApp: true,
                sharedStore: sharedStore,
                shields: store,
                monitoredActivities: Set(center.activities.map(\.rawValue)),
                startingActivity: callback == .intervalDidStart ? activity : nil
            )
        else { return }
        if plan.differs(from: before)
            || sharedStore.widgetTimelineState != widgetBefore
            || SharedConstants.isTimedUnblockActivity(activity)
            || SharedConstants.isScheduleActivity(activity)
        {
            WidgetCenter.shared.reloadAllTimelines()
        }
        CallbackLog.record(
            "monitor \(callback.rawValue) \(label(for: activity)): "
                + "[shields \(summary(before)) -> \(summary(plan))]"
        )
    }

    private func summary(_ plan: ShieldPlan) -> String {
        "\(plan.applications.count) apps, \(plan.categories.count) cats"
    }

    private func label(for activity: String) -> String {
        sharedStore.loadSchedules()
            .first { SharedConstants.scheduleActivityName(for: $0.id) == activity }
            .map { "\"\($0.name)\"" } ?? activity
    }
}
