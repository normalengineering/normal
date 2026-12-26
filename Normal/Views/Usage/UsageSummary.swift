import Foundation

struct UsageSummary: Equatable {
    enum Status: Equatable {
        case paused
        case reached(Int)
        case warning
        case available
    }

    let limitCount: Int
    let status: Status

    init(states: [UsageLimitState], isPaused: Bool) {
        limitCount = states.count
        let reachedCount = states.filter { $0 == .reached }.count
        if isPaused {
            status = .paused
        } else if reachedCount > 0 {
            status = .reached(reachedCount)
        } else if states.contains(.warning) {
            status = .warning
        } else {
            status = .available
        }
    }
}
