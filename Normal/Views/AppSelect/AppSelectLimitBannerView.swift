import FamilyControls
import SwiftUI

struct SelectionLimitWarning {
    enum Source {
        case appSelect, includingDailyLimits, combinedOnly
    }

    let counts: String
    let source: Source

    init?(selection: FamilyActivitySelection, dailyLimits: FamilyActivitySelection) {
        let overLimit = selection.union(dailyLimits).overLimit
        guard !overLimit.isEmpty else { return nil }

        counts = overLimit.selectedTokenCounts
        let dailyLimitsFit = dailyLimits.overLimit.isEmpty
        if dailyLimitsFit && overLimit.isSubset(of: selection) {
            source = .appSelect
        } else if dailyLimitsFit && selection.overLimit.isEmpty {
            source = .combinedOnly
        } else {
            source = .includingDailyLimits
        }
    }
}

extension FamilyActivitySelection {
    fileprivate var overLimit: FamilyActivitySelection {
        var result = self
        if applicationTokens.count <= ScreenTimeLimits.maxBlockedItems { result.applicationTokens = [] }
        if webDomainTokens.count <= ScreenTimeLimits.maxBlockedItems { result.webDomainTokens = [] }
        if categoryTokens.count <= ScreenTimeLimits.maxBlockedItems { result.categoryTokens = [] }
        return result
    }
}

struct AppSelectLimitBannerView: View {
    let selection: FamilyActivitySelection
    let dailyLimits: FamilyActivitySelection

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.defaultMinListRowHeight) private var rowHeight

    var body: some View {
        if let warning = SelectionLimitWarning(selection: selection, dailyLimits: dailyLimits) {
            Section {
                VStack(alignment: .leading, spacing: DS.Spacing.sm) {
                    AdaptiveStack(spacing: DS.Spacing.sm) {
                        Label {
                            Text("Blocking may fail")
                        } icon: {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        }
                        .font(.headline)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Text(verbatim: warning.counts)
                            .font(.subheadline.weight(.medium).monospacedDigit())
                    }
                    switch warning.source {
                    case .combinedOnly:
                        Text(
                            "iOS can block up to \(ScreenTimeLimits.maxBlockedItems) of each type at once across App Select and Max Daily Limits you’ve reached. Blocking may still work if some items appear on both lists."
                        )
                    case .includingDailyLimits:
                        Text(
                            "iOS can block up to \(ScreenTimeLimits.maxBlockedItems) of each type at once, including items in Max Daily Limits you’ve reached."
                        )
                    case .appSelect:
                        Text("iOS can block up to \(ScreenTimeLimits.maxBlockedItems) of each type from App Select at once. You can still save.")
                    }
                    VStack(spacing: 0) {
                        Divider()
                        DisclosureGroup {
                            examples(for: warning.source)
                        } label: {
                            Text("Learn more")
                                .frame(minHeight: rowHeight)
                        }
                        .tint(.primary)
                    }
                }
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.all, dynamicTypeSize.isAccessibilitySize ? DS.Spacing.sm : nil)
                .messageBackground(.yellow)
                .padding(DS.Spacing.sm)
                .standaloneListRow()
            }
        }
    }

    private func examples(for source: SelectionLimitWarning.Source) -> some View {
        VStack(alignment: .leading, spacing: DS.Spacing.md) {
            example(
                Text("20 apps + 40 websites + 2 categories"),
                Text("This fits because each type is under 50."),
                icon: "checkmark.circle.fill", color: .green)
            if source == .combinedOnly {
                example(
                    Text("30 apps on each list"),
                    Text("If 10 are on both lists, that’s 50 different apps."),
                    icon: "square.on.square", color: .secondary)
            }
            example(
                Text("51 different apps"),
                Text("If you try to block all 51 at once, iOS may leave them all unblocked."),
                icon: "exclamationmark.triangle.fill", color: .orange)
            Text("The count shows what you selected, even if those items are unblocked.")
                .font(.footnote)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func example(_ title: Text, _ explanation: Text, icon: String, color: Color) -> some View {
        Label {
            VStack(alignment: .leading, spacing: DS.Spacing.xs) {
                title.fontWeight(.semibold)
                explanation
            }
        } icon: {
            Image(systemName: icon)
                .foregroundStyle(color)
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine)
    }
}
