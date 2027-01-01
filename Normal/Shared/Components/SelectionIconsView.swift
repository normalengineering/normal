import FamilyControls
import ManagedSettings
import SwiftUI

struct SelectionIconsView: View {
    let tokens: [AnyHashable]
    var customDomains: [String] = []
    var limit: Int?

    private enum Item: Hashable {
        case token(AnyHashable)
        case domain(String)
    }

    var body: some View {
        let items = tokens.sortedStably.map(Item.token) + customDomains.map(Item.domain)
        let shown = limit.map { Array(items.prefix($0)) } ?? items

        ForEach(shown, id: \.self) { item in
            Group {
                switch item {
                case .token(let token):
                    if let kind = SelectedTokenKind(token) {
                        SelectionTokenLabel(kind: kind)
                    }
                case .domain(let domain):
                    Image(systemName: "globe")
                        .foregroundStyle(.blue.opacity(0.45))
                        .overlay {
                            Text(domain.prefix(1).lowercased())
                                .font(.system(size: 12, weight: .medium, design: .rounded))
                                .foregroundStyle(.blue)
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(Text(verbatim: domain))
                }
            }
            .labelStyle(.iconOnly)
        }
    }
}
