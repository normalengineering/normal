import SwiftUI

struct ExpandableSection<Content: View>: View {
    let title: LocalizedStringKey
    @Binding var isExpanded: Bool
    @ViewBuilder var content: Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var contentHeight: CGFloat = 0

    private var animation: Animation? {
        reduceMotion ? nil : .easeInOut(duration: 0.3)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(animation) { isExpanded.toggle() }
            } label: {
                HStack {
                    Text(title)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.leading)
                    Spacer()
                    Image(systemName: "chevron.down")
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isExpanded ? 180 : 0))
                }
                .padding(.vertical, DS.Spacing.md)
                .contentShape(Rectangle())
            }
            .accessibilityIdentifier("expandableSection")
            .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
            .buttonStyle(.plain)

            content
                .padding(.bottom, DS.Spacing.md)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) {
                    $0.size.height
                } action: { height in
                    withAnimation(isExpanded ? animation : nil) { contentHeight = height }
                }
                .frame(height: isExpanded ? contentHeight : 0, alignment: .top)
                .clipped()
                .opacity(isExpanded ? 1 : 0)
                .accessibilityHidden(!isExpanded)
        }
    }
}
