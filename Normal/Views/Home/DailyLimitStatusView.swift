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
                tint: tint(for: summary),
                title: Text("Max Daily Limits"),
                subtitle: subtitle(for: summary)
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

    private func tint(for summary: UsageSummary) -> Color {
        switch summary.status {
        case .off: .red
        case .paused: .orange
        case .reached: UsageLimitState.reached.color
        case .warning: UsageLimitState.warning.color
        case .available: UsageLimitState.under.color
        }
    }

    private func subtitle(for summary: UsageSummary) -> Text {
        switch summary.status {
        case .off: Text("Off")
        case .paused: Text("Paused")
        case .reached(let reachedCount): Text("\(reachedCount) of \(summary.limitCount) Reached")
        case .warning: Text(UsageLimitState.warning.label)
        case .available: Text("0 of \(summary.limitCount) Reached")
        }
    }
}
