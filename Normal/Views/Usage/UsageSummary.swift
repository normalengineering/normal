import SwiftUI

struct UsageSummary: Equatable {
    enum Status: Equatable {
        case off
        case paused
        case reached(Int)
        case warning
        case available
    }

    let limitCount: Int
    let status: Status

    init(states: [UsageLimitState], isPaused: Bool, isOff: Bool = false) {
        limitCount = states.count
        let reachedCount = states.filter { $0 == .reached }.count
        if isOff {
            status = .off
        } else if isPaused {
            status = .paused
        } else if reachedCount > 0 {
            status = .reached(reachedCount)
        } else if states.contains(.warning) {
            status = .warning
        } else {
            status = .available
        }
    }

    var label: Text {
        switch status {
        case .off: Text("Off")
        case .paused: Text("Paused")
        case .warning: Text(UsageLimitState.warning.label)
        case .reached(let count): reachedLabel(count)
        case .available: reachedLabel(0)
        }
    }

    private func reachedLabel(_ count: Int) -> Text {
        Text("\(count) of \(limitCount) Reached")
    }

    var tint: Color {
        switch status {
        case .off: .red
        case .paused: .orange
        case .reached: UsageLimitState.reached.color
        case .warning: UsageLimitState.warning.color
        case .available: UsageLimitState.under.color
        }
    }
}
