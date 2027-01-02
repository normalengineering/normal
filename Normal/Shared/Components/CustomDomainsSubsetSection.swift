import SwiftUI

struct CustomDomainSubsetRow: View {
    let domain: String
    @Binding var selected: [String]
    var isEditable: Bool = true

    private var isOn: Bool {
        selected.contains(where: CustomDomains.matching(domain))
    }

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: DS.Spacing.md) {
                Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                    .font(.title2)
                    .foregroundStyle(isOn ? Color.accentColor : Color.secondary.opacity(0.45))
                Label(domain, systemImage: "globe")
                Spacer()
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(!isEditable)
        .sensoryFeedback(.selection, trigger: isOn)
        .accessibilityIdentifier("customDomains.row.\(domain)")
    }

    private func toggle() {
        if isOn {
            selected.removeAll(where: CustomDomains.matching(domain))
        } else {
            selected.append(domain)
        }
    }
}

struct CustomDomainsSubsetSection: View {
    let available: [String]
    @Binding var selected: [String]

    var body: some View {
        Section("Custom Domains") {
            if available.isEmpty {
                Text("No custom domains yet. Add them in App Select.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(available, id: \.self) { domain in
                    CustomDomainSubsetRow(domain: domain, selected: $selected)
                }
            }
        }
    }
}

struct CustomDomainsSubsetLink: View {
    let available: [String]
    @Binding var selected: [String]
    var isEditable: Bool = true
    var disabledMessage: LocalizedStringKey = BlockedMessage.customDomains

    private var effectiveCount: Int {
        CustomDomains.subset(selected, of: available).count
    }

    var body: some View {
        NavigationLink {
            CustomDomainsSubsetEditor(
                available: available,
                selected: $selected,
                isEditable: isEditable,
                disabledMessage: disabledMessage
            )
        } label: {
            CountRow(title: "Custom Domains", count: effectiveCount)
                .opacity(isEditable ? 1 : DS.Opacity.dim)
        }
        .accessibilityIdentifier("customDomains.subsetLink")
    }
}

struct CustomDomainsSubsetEditor: View {
    let available: [String]
    @Binding var selected: [String]
    var isEditable: Bool = true
    var disabledMessage: LocalizedStringKey = BlockedMessage.customDomains

    var body: some View {
        Form {
            Section {
                if available.isEmpty {
                    Text("No custom domains yet. Add them in App Select.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(available, id: \.self) { domain in
                        CustomDomainSubsetRow(domain: domain, selected: $selected, isEditable: isEditable)
                    }
                }
            } footer: {
                if !isEditable {
                    Text(disabledMessage)
                }
            }
        }
        .navigationTitle("Custom Domains")
        .navigationBarTitleDisplayMode(.inline)
    }
}
