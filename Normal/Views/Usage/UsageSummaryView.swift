import SwiftData
import SwiftUI

struct UsageSummaryView: View {
    @Environment(UsageLimitService.self) private var usageLimitService

    @Query(sort: [SortDescriptor(\UsageLimit.sortIndex)]) private var limits: [UsageLimit]

    var body: some View {
        NavigationLink {
            UsageView()
        } label: {
            HStack {
                Text("Max Daily Limits")
                    .foregroundStyle(.primary)
                Spacer()
                if !limits.isEmpty {
                    status(usageLimitService.summary(for: limits))
                }
            }
        }
        .accessibilityIdentifier("settings.maxDailyLimitsLink")
    }

    @ViewBuilder
    private func status(_ summary: UsageSummary) -> some View {
        switch summary.status {
        case .off:
            Text("Off")
                .foregroundStyle(.red)
        case .paused:
            Text("Paused")
                .foregroundStyle(.secondary)
        case .reached(let reachedCount):
            Text("\(reachedCount) of \(summary.limitCount) Reached")
                .foregroundStyle(UsageLimitState.reached.color)
        case .warning:
            Text(UsageLimitState.warning.label)
                .foregroundStyle(UsageLimitState.warning.color)
        case .available:
            Text("\(summary.limitCount)")
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
    }
}

extension UsageLimitService {
    func summary(for limits: [UsageLimit]) -> UsageSummary {
        let states = states(for: limits)
        return UsageSummary(
            states: limits.map { states[$0.id] ?? .under },
            isPaused: isDayOverridden(),
            isOff: registrationFailure != nil
        )
    }
}
