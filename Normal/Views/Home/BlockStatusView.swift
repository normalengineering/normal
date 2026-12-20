import SwiftData
import SwiftUI

struct BlockStatusView: View {
    @Environment(ScreenTimeService.self) private var screenTimeService
    @Query private var allSettings: [Settings]

    let mainSelection: SelectedApps

    private var customDomains: [String] {
        (allSettings.first?.enableCustomDomains ?? false) ? mainSelection.customDomains : []
    }

    private var status: BlockStatus {
        screenTimeService.blockStatus(selection: mainSelection.selection, customDomains: customDomains)
    }

    private var totalCount: Int {
        mainSelection.selection.count + customDomains.count
    }

    private var blockedCount: Int {
        screenTimeService.blockedCount(selection: mainSelection.selection, customDomains: customDomains)
    }

    private var extraBlockedCount: Int {
        max(0, screenTimeService.activeShieldCount() - blockedCount)
    }

    var body: some View {
        Section {
            NavigationLink {
                StatusDetailView(mainSelection: mainSelection)
            } label: {
                statusRow
            }
            .accessibilityIdentifier("home.statusLink")
        } header: {
            Text("Status")
        } footer: {
            if extraBlockedCount > 0 {
                Text("^[\(extraBlockedCount) previously selected item](inflect: true) still blocked until unblocked.")
            }
        }
    }

    private var statusRow: some View {
        SummaryRow(
            systemImage: status.icon,
            tint: status.color,
            title: Text(LocalizedStringKey(status.title)),
            subtitle: Text("\(blockedCount) of \(totalCount) Blocked")
        )
    }
}
