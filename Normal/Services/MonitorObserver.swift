import Foundation
import OSLog
import notify

final class MonitorObserver {
    private var token = Int32(NOTIFY_TOKEN_INVALID)

    init(onUpdate: @escaping @MainActor () -> Void) {
        let status = notify_register_dispatch(ShieldReconciler.monitorDidReconcile, &token, .main) { _ in
            MainActor.assumeIsolated(onUpdate)
        }
        if status != NOTIFY_STATUS_OK {
            Logger(subsystem: "com.normalengineering.normal", category: "Monitor")
                .error("Could not observe monitor updates: \(status)")
        }
    }

    deinit {
        if token != NOTIFY_TOKEN_INVALID { notify_cancel(token) }
    }
}
