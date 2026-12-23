import SwiftData
import SwiftUI

struct BlockStatusView: View {
    @Query private var allSettings: [Settings]

    let mainSelection: SelectedApps

    private var customDomains: [String] {
        (allSettings.first?.enableCustomDomains ?? false) ? mainSelection.customDomains : []
    }

    var body: some View {
        BlockStatusSection(selection: mainSelection.selection, customDomains: customDomains) { statusRow in
            NavigationLink {
                StatusDetailView(mainSelection: mainSelection)
            } label: {
                statusRow
            }
            .accessibilityIdentifier("home.statusLink")
        }
    }
}
