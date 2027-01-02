import FamilyControls
import SwiftUI

struct SelectionLimitWarning {
    enum Source {
        case appSelect, dailyLimits, both
    }

    let counts: String
    let source: Source

    init?(selection: FamilyActivitySelection, dailyLimits: FamilyActivitySelection) {
        var overLimit = selection.union(dailyLimits)
        if overLimit.applicationTokens.count <= ScreenTimeLimits.maxBlockedItems { overLimit.applicationTokens = [] }
        if overLimit.webDomainTokens.count <= ScreenTimeLimits.maxBlockedItems { overLimit.webDomainTokens = [] }
        if overLimit.categoryTokens.count <= ScreenTimeLimits.maxBlockedItems { overLimit.categoryTokens = [] }
        guard !overLimit.isEmpty else { return nil }

        counts = overLimit.selectedTokenCounts
        let fromLimits = overLimit.intersection(dailyLimits)
        if fromLimits.isEmpty {
            source = .appSelect
        } else if !fromLimits.applicationTokens.isEmpty && !selection.applicationTokens.isEmpty
            || !fromLimits.webDomainTokens.isEmpty && !selection.webDomainTokens.isEmpty
            || !fromLimits.categoryTokens.isEmpty && !selection.categoryTokens.isEmpty
        {
            source = .both
        } else {
            source = .dailyLimits
        }
    }
}

struct AppSelectLimitBannerView: View {
    let selection: FamilyActivitySelection
    let dailyLimits: FamilyActivitySelection

    var body: some View {
        if let warning = SelectionLimitWarning(selection: selection, dailyLimits: dailyLimits) {
            Section {
                VStack(alignment: .leading, spacing: DS.Spacing.sm) {
                    Label("Blocking may fail", systemImage: "exclamationmark.triangle.fill")
                        .font(.headline)
                        .foregroundStyle(.orange)
                    Text(verbatim: warning.counts)
                        .font(.subheadline.bold())
                    switch warning.source {
                    case .both:
                        Text(
                            "App Select and Max Daily Limits share a limit of \(ScreenTimeLimits.maxBlockedItems) per type. Items on both lists count once. Normal may count them twice if iOS changes their IDs."
                        )
                    case .dailyLimits:
                        Text("iOS can block up to \(ScreenTimeLimits.maxBlockedItems) of each type at once, including items in Max Daily Limits.")
                    case .appSelect:
                        Text("In App Select, choose up to \(ScreenTimeLimits.maxBlockedItems) of each type so iOS can block them.")
                    }
                }
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, DS.Spacing.xs)
            }
        }
    }
}
