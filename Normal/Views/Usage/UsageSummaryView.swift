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
        case .available:
            Text("\(summary.limitCount)")
                .monospacedDigit()
                .foregroundStyle(.secondary)
        case .paused:
            summary.label.foregroundStyle(.secondary)
        default:
            summary.label.foregroundStyle(summary.tint)
        }
    }
}
