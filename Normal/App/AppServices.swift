import DeviceActivity
import Foundation

@MainActor
final class AppServices {
    let screenTime: ScreenTimeService
    let timedUnblock: TimedUnblockService
    let schedule: ScheduleService
    let appReview: AppReviewService
    let emergencyUnblock: EmergencyUnblockService
    let usageLimit: UsageLimitService
    let editSession: EditSessionService
    let unlockInbox = UnlockRequestInbox()

    init(pendingEdits: PendingEdits?) {
        if UITestSupport.isActive {
            let center = UITestDeviceActivityCenter()
            let store = SharedStore(
                defaults: UserDefaults(suiteName: "uitest-\(UUID().uuidString)")!,
                lockURL: URL.temporaryDirectory.appending(path: "uitest-shields.lock")
            )
            store.setCustomDomainsEnabled(UITestSupport.customDomains)
            UITestSupport.preparePendingBlock(in: store)
            if let usedMinutes = UITestSupport.usageMinutesToday {
                center.onUsageLimitsStarted = { events in
                    for (name, event) in events
                    where event.includesPastActivity
                        && (event.threshold.hour ?? 0) * 60 + (event.threshold.minute ?? 0) <= usedMinutes
                    {
                        if let id = SharedConstants.usageLimitID(fromEventName: name.rawValue) {
                            store.recordUsageState(.reached, for: id)
                        }
                    }
                }
            }
            let screenTime = ScreenTimeService(sharedStore: store, activityCenter: center)
            self.screenTime = screenTime
            timedUnblock = TimedUnblockService(
                activityCenter: center,
                sharedStore: store,
                onExpirationAt: { screenTime.reconcile(at: $0) }
            )
            schedule = ScheduleService(activityCenter: center, sharedStore: store)
            appReview = AppReviewService(
                defaults: UserDefaults(suiteName: "uitest-review-\(UUID().uuidString)")!
            )
            emergencyUnblock = EmergencyUnblockService(ledger: InMemoryEmergencyUnblockLedger())
            usageLimit = UsageLimitService(
                activityCenter: center,
                sharedStore: store,
                ledger: InMemoryUsageLimitLedger()
            )
            editSession = EditSessionService(
                defaults: UserDefaults(suiteName: "uitest-edit-\(UUID().uuidString)")!
            )
        } else {
            let screenTime = ScreenTimeService()
            self.screenTime = screenTime
            schedule = ScheduleService(pendingEdits: pendingEdits)
            timedUnblock = TimedUnblockService(screenTime: screenTime, scheduleService: schedule)
            appReview = AppReviewService()
            emergencyUnblock = EmergencyUnblockService(ledger: KeychainEmergencyUnblockLedger())
            usageLimit = UsageLimitService()
            editSession = EditSessionService()
        }
    }
}
