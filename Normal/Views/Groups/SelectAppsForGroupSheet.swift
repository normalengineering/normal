import FamilyControls
import ManagedSettings
import SwiftData
import SwiftUI

enum SelectionSaveResult {
    case saved
    case failed(String = String(localized: "Couldn't update your block. Try again."))
}

struct SelectionRepairRequest: Identifiable {
    let id = UUID()
    let retry: FailedSelectionRepair?
}

struct FailedSelectionRepair {
    let original: SelectionConstraint
    let selection: FamilyActivitySelection
    let domains: [String]
    let message: String

    func restored(for current: SelectionConstraint, main: SelectedApps?) -> Self? {
        guard current == original, let main else { return nil }
        return Self(
            original: original,
            selection: selection.intersection(main.selection),
            domains: CustomDomains.selectionToSave(domains, main: main.customDomains, enabled: current.customDomainsEnabled),
            message: message
        )
    }
}

struct SelectAppsForGroupSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EditAccess private var editState
    @Query private var selectedApps: [SelectedApps]
    @Query private var allSettings: [Settings]

    @Binding var selection: FamilyActivitySelection
    var customDomains: Binding<[String]>?
    var retry: FailedSelectionRepair?
    var failedRepair: Binding<FailedSelectionRepair?>?
    var saveBlockedMessage: LocalizedStringKey?
    var onSave: ((FamilyActivitySelection, [String]) -> SelectionSaveResult)?

    @State private var workingSelection = FamilyActivitySelection()
    @State private var workingDomains: [String] = []
    @State private var sortedCategories: [ActivityCategoryToken] = []
    @State private var sortedApps: [ApplicationToken] = []
    @State private var sortedDomains: [WebDomainToken] = []
    @State private var saveErrorMessage: String?
    @State private var prepared = false

    private var mainSelection: FamilyActivitySelection? {
        selectedApps.first?.selection
    }

    private var mainDomains: [String] {
        selectedApps.first?.customDomains ?? []
    }

    private var customDomainsEnabled: Bool {
        allSettings.first?.enableCustomDomains ?? false
    }

    private var showsDomains: Bool {
        customDomains != nil && customDomainsEnabled && !mainDomains.isEmpty
    }

    private var hasContent: Bool {
        !sortedCategories.isEmpty || !sortedApps.isEmpty || !sortedDomains.isEmpty || showsDomains
    }

    private var original: SelectionConstraint {
        SelectionConstraint(
            selection: selection, customDomains: customDomains?.wrappedValue ?? [], customDomainsEnabled: customDomainsEnabled
        )
    }

    private var filteredDomains: [String] {
        CustomDomains.selectionToSave(workingDomains, main: mainDomains, enabled: customDomainsEnabled)
    }

    var body: some View {
        NavigationStack {
            content
                .disabled(editState.isBlocked || saveBlockedMessage != nil)
                .editProtectionBar(editState, unblockAllMessage: "Unblock all apps to edit selection.") {
                    if let saveBlockedMessage {
                        FooterMessage(text: saveBlockedMessage)
                    }
                }
                .safeAreaInset(edge: .bottom) {
                    if let saveErrorMessage {
                        MessageView(message: saveErrorMessage, color: .red).padding()
                    }
                }
                .navigationTitle("Select Apps")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done", action: save)
                            .fontWeight(.semibold)
                            .disabled(
                                editState.isBlocked || saveBlockedMessage != nil
                                    || (onSave != nil && workingSelection.isEmpty && (!showsDomains || filteredDomains.isEmpty))
                            )
                    }
                }
        }
        .editUnblockHost()
        .onChange(of: editState, initial: true) { _, state in
            guard state == .requiresUnblockAll else { return }
            if let saveErrorMessage {
                failedRepair?.wrappedValue = FailedSelectionRepair(
                    original: original, selection: workingSelection, domains: workingDomains, message: saveErrorMessage
                )
            } else if !prepared, let retry {
                failedRepair?.wrappedValue = retry
            }
            dismiss()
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

    private func save() {
        guard !editState.isBlocked, saveBlockedMessage == nil else {
            saveErrorMessage = String(localized: "Couldn't update your block. Try again.")
            return
        }
        if let onSave {
            if case .failed(let message) = onSave(workingSelection, filteredDomains) {
                saveErrorMessage = message
                return
            }
        } else {
            selection = workingSelection
            customDomains?.wrappedValue = filteredDomains
        }
        saveErrorMessage = nil
        dismiss()
    }

    private func prepare() {
        guard !prepared, editState != .requiresUnblockAll else { return }
        prepared = true
        let retry = retry?.restored(for: original, main: selectedApps.first)
        saveErrorMessage = retry?.message
        if let mainSelection {
            if let retry {
                workingSelection = retry.selection
            } else if selection.isSubset(of: mainSelection) {
                workingSelection = selection
            }
            sortedCategories = mainSelection.categoryTokens.sortedStably
            sortedApps = mainSelection.applicationTokens.sortedStably
            sortedDomains = mainSelection.webDomainTokens.sortedStably
        }
        workingDomains = retry?.domains ?? original.customDomains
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
