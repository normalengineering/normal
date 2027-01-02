import SwiftUI

struct DailyLimitStatusView: View {
    @Environment(UsageLimitService.self) private var usageLimitService

    let limits: [UsageLimit]

    var body: some View {
        let summary = usageLimitService.summary(for: limits)
        NavigationLink {
            UsageView()
        } label: {
            SummaryRow(
                systemImage: icon(for: summary),
                tint: summary.tint,
                title: Text("Max Daily Limits"),
                subtitle: summary.label
            )
        }
        .accessibilityIdentifier("home.maxDailyLimitsLink")
    }

    private func icon(for summary: UsageSummary) -> String {
        switch summary.status {
        case .off: "exclamationmark.triangle.fill"
        case .paused: "pause.circle.fill"
        case .reached: UsageLimitState.reached.icon
        case .warning: UsageLimitState.warning.icon
        case .available: UsageLimitState.under.icon
        }
    }
}
