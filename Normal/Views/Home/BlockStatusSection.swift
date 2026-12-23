import FamilyControls
import SwiftUI

struct BlockStatusSection<Row: View>: View {
    @Environment(ScreenTimeService.self) private var screenTimeService

    let selection: FamilyActivitySelection
    let customDomains: [String]
    @ViewBuilder let row: (SummaryRow) -> Row

    var body: some View {
        let blockedCount = screenTimeService.activeShieldCount(selection: selection, customDomains: customDomains)
        let otherCount = screenTimeService.activeShieldCount() - blockedCount
        let status = screenTimeService.blockStatus(selection: selection, customDomains: customDomains)
            .includingOtherShields(otherCount)
        Section {
            row(
                SummaryRow(
                    systemImage: status.icon,
                    tint: status.color,
                    title: Text(LocalizedStringKey(status.title)),
                    subtitle: Text("\(blockedCount) of \(selection.count + customDomains.count) Blocked")
                )
            )
        } header: {
            Text("Status")
        } footer: {
            if otherCount > 0 {
                Text("Also blocking ^[\(otherCount) item](inflect: true) from an earlier selection.")
            }
        }
    }
}

extension BlockStatusSection where Row == SummaryRow {
    init(selection: FamilyActivitySelection, customDomains: [String]) {
        self.init(selection: selection, customDomains: customDomains) { $0 }
    }
}
