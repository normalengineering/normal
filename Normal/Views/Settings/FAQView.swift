import SwiftUI

struct FAQView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Spacing.xxl) {
                ForEach(FAQContent.sections) { section in
                    GroupedSection(header: Text(section.title)) {
                        ForEach(Array(section.entries.enumerated()), id: \.element.id) { index, entry in
                            if index > 0 {
                                Divider()
                            }
                            FAQItem(question: entry.question, answer: entry.answer)
                                .padding(.vertical, DS.Spacing.md)
                        }
                    }
                }
            }
            .padding(DS.Spacing.lg)
        }
        .background(Color(.systemGroupedBackground))
    }
}
