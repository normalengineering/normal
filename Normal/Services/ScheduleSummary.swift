import Foundation

struct ScheduleSummary: Equatable {
    let total: Int
    let enabled: Int
    let activeNow: Int

    var disabled: Int {
        total - enabled
    }

    init(schedules: [BlockSchedule], now: Date = .now, isInSync: (BlockSchedule) -> Bool = { _ in true }) {
        let running = schedules.filter { $0.isEnabled && isInSync($0) }
        total = schedules.count
        enabled = running.count
        activeNow = running.filter { $0.isActive(at: now) }.count
    }
}
