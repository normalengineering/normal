import SwiftData
import SwiftUI

struct CustomDomainsEditor: View {
    @Binding var domains: [String]

    @EditAccess private var editState
    @Query private var schedules: [BlockSchedule]

    private var canRemove: Bool { !editState.isBlocked }

    @State private var pendingDeletion: String?
    @State private var input = ""
    @State private var error: String?
    @State private var messageVersion = 0

    var body: some View {
        Form {
            inputSection
                .disabled(editState == .checkingBlocks)
            if !domains.isEmpty {
                domainsSection
            }
        }
        .navigationTitle("Custom Domains")
        .navigationBarTitleDisplayMode(.inline)
        .editProtectionBar(editState, unblockAllMessage: BlockedMessage.customDomains)
        .alert(
            "Delete Website?",
            isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }),
            presenting: pendingDeletion
        ) { domain in
            Button("Delete", role: .destructive) { remove(domain) }
            Button("Cancel", role: .cancel) {}
        } message: { domain in
            Text("Schedules that use \(domain) turn off immediately. Apps may block again.")
        }
        .sensoryFeedback(trigger: messageVersion) { _, _ in
            error == nil ? .impact(weight: .medium) : .warning
        }
        .task(id: messageVersion) {
            guard error != nil else { return }
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            error = nil
        }
    }

    private var inputSection: some View {
        Section {
            HStack {
                TextField("example.com", text: $input)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .onSubmit(add)
                    .accessibilityIdentifier("customDomains.field")
                Button("Add", action: add)
                    .disabled(input.trimmingCharacters(in: .whitespaces).isEmpty)
                    .accessibilityIdentifier("customDomains.addButton")
            }
        } footer: {
            let warning = CustomDomains.limitWarning(count: domains.count)
            if error != nil || warning != nil {
                VStack(alignment: .leading, spacing: DS.Spacing.xs) {
                    if let error { Text(error).foregroundStyle(.red) }
                    if let warning { Text(warning).foregroundStyle(.orange) }
                }
            }
        }
    }

    private var domainsSection: some View {
        Section {
            ForEach(domains, id: \.self) { domain in
                HStack {
                    Label(domain, systemImage: "globe")
                    if canRemove {
                        Spacer()
                        deleteButton(domain)
                    }
                }
                .swipeActions {
                    if canRemove {
                        Button("Delete", systemImage: "trash") { attemptDelete(domain) }
                            .tint(.red)
                    }
                }
            }
        }
    }

    private func deleteButton(_ domain: String) -> some View {
        Button(role: .destructive) {
            attemptDelete(domain)
        } label: {
            Image(systemName: "minus.circle.fill")
                .font(.title3)
                .foregroundStyle(.red)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Delete \(domain)")
        .accessibilityIdentifier("customDomains.delete.\(domain)")
    }

    private func show(_ message: String?) {
        error = message
        messageVersion += 1
    }

    private func add() {
        guard editState != .checkingBlocks else { return }
        switch CustomDomains.evaluateAdd(input, existing: domains) {
        case .invalid:
            show("Enter a valid domain like example.com.")
        case .duplicate(let domain):
            show("\(domain) already added")
            input = ""
        case .added(let domain):
            withAnimation(.snappy(duration: 0.2)) { domains.append(domain) }
            input = ""
            show(nil)
        }
    }

    private func attemptDelete(_ domain: String) {
        let remaining = domains.filter { $0 != domain }
        if schedules.contains(where: { $0.isEnabled && CustomDomains.needsResync($0.customDomains, main: remaining) }) {
            pendingDeletion = domain
        } else {
            remove(domain)
        }
    }

    private func remove(_ domain: String) {
        withAnimation(.snappy(duration: 0.2)) { domains.removeAll { $0 == domain } }
        show(nil)
    }
}
