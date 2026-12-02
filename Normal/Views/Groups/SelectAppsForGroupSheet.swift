import FamilyControls
import ManagedSettings
import SwiftData
import SwiftUI

struct SelectAppsForGroupSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EditAccess private var editAccess
    @Query private var selectedApps: [SelectedApps]
    @Query private var allSettings: [Settings]

    @Binding var selection: FamilyActivitySelection
    var customDomains: Binding<[String]>?
    var saveBlockedMessage: LocalizedStringKey?
    var saveErrorMessage: String?
    var editProtectionMessage: LocalizedStringKey?
    var onSave: ((FamilyActivitySelection, [String]) -> Bool)?

    @State private var workingSelection = FamilyActivitySelection()
    @State private var workingDomains: [String] = []
    @State private var sortedCategories: [ActivityCategoryToken] = []
    @State private var sortedApps: [ApplicationToken] = []
    @State private var sortedDomains: [WebDomainToken] = []

    private var mainSelection: FamilyActivitySelection? {
        selectedApps.first?.selection
    }

    private var mainDomains: [String] {
        selectedApps.first?.customDomains ?? []
    }

    private var showsDomains: Bool {
        customDomains != nil
            && (allSettings.first?.enableCustomDomains ?? false)
            && !mainDomains.isEmpty
    }

    private var hasContent: Bool {
        !sortedCategories.isEmpty || !sortedApps.isEmpty || !sortedDomains.isEmpty || showsDomains
    }

    private var isSaveBlocked: Bool {
        saveBlockedMessage != nil || (editProtectionMessage != nil && editAccess.isBlocked)
    }

    var body: some View {
        if let editProtectionMessage {
            sheetContent(editProtectionMessage: editProtectionMessage)
                .editUnblockHost()
        } else {
            sheetContent(editProtectionMessage: nil)
        }
    }

    private func sheetContent(editProtectionMessage: LocalizedStringKey?) -> some View {
        let bodyContent = VStack(spacing: 0) {
            content
            if let saveErrorMessage {
                MessageView(message: saveErrorMessage, color: .red)
                    .padding()
            }
        }
        return NavigationStack {
            Group {
                if let editProtectionMessage {
                    bodyContent
                        .editProtectionBar(unblockAllMessage: editProtectionMessage) {
                            if let saveBlockedMessage {
                                FooterMessage(text: saveBlockedMessage)
                            }
                        }
                } else {
                    bodyContent
                        .bottomFooter {
                            if let saveBlockedMessage {
                                FooterMessage(text: saveBlockedMessage)
                            }
                        }
                }
            }
            .navigationTitle("Select Apps")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        let filteredDomains = CustomDomains.subset(workingDomains, of: mainDomains)
                        if let onSave {
                            guard !isSaveBlocked, onSave(workingSelection, filteredDomains) else { return }
                        } else {
                            selection = workingSelection
                            customDomains?.wrappedValue = filteredDomains
                        }
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .disabled(
                        isSaveBlocked
                            || (onSave != nil && workingSelection.isEmpty && (!showsDomains || workingDomains.isEmpty))
                    )
                }
            }
        }
        .onAppear(perform: prepare)
    }

    @ViewBuilder
    private var content: some View {
        if hasContent {
            List {
                tokenSection(title: "Categories", tokens: sortedCategories)
                tokenSection(title: "Apps", tokens: sortedApps)
                tokenSection(title: "Websites", tokens: sortedDomains)
                if showsDomains {
                    CustomDomainsSubsetSection(available: mainDomains, selected: $workingDomains)
                }
            }
            .listStyle(.insetGrouped)
        } else {
            ContentUnavailableView(
                "No Apps Available",
                systemImage: "apps.iphone",
                description: Text("Select apps in the main picker first.")
            )
        }
    }

    @ViewBuilder
    private func tokenSection<T: Hashable>(title: LocalizedStringKey, tokens: [T]) -> some View {
        if !tokens.isEmpty {
            Section(title) {
                ForEach(tokens, id: \.self) { token in
                    row(for: token)
                }
            }
        }
    }

    private func row(for token: some Hashable) -> some View {
        let selected = isSelected(token)
        return SelectAppForGroupRowView(
            token: token as AnyHashable,
            isSelected: selected,
            action: { toggle(token) }
        )
        .overlay(alignment: .trailing) {
            if selected {
                Image(systemName: "checkmark")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.tint)
            }
        }
    }

    private func prepare() {
        if let mainSelection, selection.isSubset(of: mainSelection) {
            workingSelection = selection
        } else {
            workingSelection = FamilyActivitySelection()
        }
        if let mainSelection {
            sortedCategories = mainSelection.categoryTokens.sortedStably
            sortedApps = mainSelection.applicationTokens.sortedStably
            sortedDomains = mainSelection.webDomainTokens.sortedStably
        }
        workingDomains = CustomDomains.subset(customDomains?.wrappedValue ?? [], of: mainDomains)
    }

    private func isSelected(_ token: some Hashable) -> Bool {
        if let app = token as? ApplicationToken {
            workingSelection.applicationTokens.contains(app)
        } else if let web = token as? WebDomainToken {
            workingSelection.webDomainTokens.contains(web)
        } else if let cat = token as? ActivityCategoryToken {
            workingSelection.categoryTokens.contains(cat)
        } else {
            false
        }
    }

    private func toggle(_ token: some Hashable) {
        if let app = token as? ApplicationToken {
            workingSelection.applicationTokens.toggle(app)
        } else if let web = token as? WebDomainToken {
            workingSelection.webDomainTokens.toggle(web)
        } else if let cat = token as? ActivityCategoryToken {
            workingSelection.categoryTokens.toggle(cat)
        }
    }
}

extension Set {
    fileprivate mutating func toggle(_ element: Element) {
        if contains(element) {
            remove(element)
        } else {
            insert(element)
        }
    }
}
