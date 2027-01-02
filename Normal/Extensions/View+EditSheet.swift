import SwiftUI

extension View {
    func editSheet<Item: Identifiable, Content: View>(
        for id: Binding<Item.ID?>,
        in items: [Item],
        @ViewBuilder content: @escaping (Item) -> Content
    ) -> some View {
        sheet(
            item: Binding(
                get: { items.first { $0.id == id.wrappedValue } },
                set: { id.wrappedValue = $0?.id }
            ),
            content: content
        )
    }
}
