import FamilyControls
import ManagedSettings
import SwiftData
import SwiftUI

enum SelectionSaveResult {
    static let failureMessage = String(localized: "Couldn't update your block. Try again.")

    case saved
    case failed(String = SelectionSaveResult.failureMessage)
}

@Observable
final class SelectionDraft: Identifiable {
    enum Phase {
        case waiting
        case editing(SelectionConstraint)
        case finished
    }

    let retry: FailedSelectionRepair?
    var phase = Phase.waiting
    var selection = FamilyActivitySelection()
    var domains: [String] = []
    var errorMessage: String?

    init(retry: FailedSelectionRepair? = nil) {
        self.retry = retry
    }
}

struct FailedSelectionRepair {
    let original: SelectionConstraint
    let selection: FamilyActivitySelection
    let domains: [String]

    func matches(_ selection: FamilyActivitySelection, domains: [String], websitesEnabled: Bool) -> Bool {
        original == SelectionConstraint(selection: selection, customDomains: domains, customDomainsEnabled: websitesEnabled)
    }

    func restored(for current: SelectionConstraint, main: SelectedApps?) -> Self? {
        guard current == original, let main else { return nil }
        return Self(
            original: original,
            selection: selection.intersection(main.selection),
            domains: CustomDomains.selectionToSave(domains, main: main.customDomains, enabled: current.customDomainsEnabled)
        )
    }
}

struct InterruptedSelectionMessage: View {
    let editState: EditProtectionState
    let hasGlobalKey: Bool
    let hasSelection: Bool

    private var message: Text {
        switch editState {
        case .checkingBlocks:
            Text(BlockedMessage.checking)
        case .requiresUnblockAll:
            Text("Your changes weren't saved. Unblock all apps, then try again.")
        case .requiresKey:
            Text("Your changes weren't saved. Tap Unblock Editing, then try again.")
        case .open, .sessionActive:
            if !hasGlobalKey {
                Text("Add a global key in the Keys tab to continue editing.")
            } else if !hasSelection {
                Text("Choose apps or websites in App Select, then try again.")
            } else {
                Text("Your changes weren't saved. Tap to try again.")
            }
        }
    }

    var body: some View {
        MessageView(text: message, color: .red)
    }
}

struct SelectAppsForGroupSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EditAccess private var editState
    @Query private var selectedApps: [SelectedApps]
    @Query private var allSettings: [Settings]

    @Binding var selection: FamilyActivitySelection
    var customDomains: Binding<[String]>?
    var repair: SelectionDraft?
    var failedRepair: Binding<FailedSelectionRepair?>?
    var saveBlockedMessage: LocalizedStringKey?
    var onSave: ((FamilyActivitySelection, [String]) -> SelectionSaveResult)?

    @State private var formDraft = SelectionDraft()
    @State private var sortedCategories: [ActivityCategoryToken] = []
    @State private var sortedApps: [ApplicationToken] = []
    @State private var sortedDomains: [WebDomainToken] = []

    private var draft: SelectionDraft { repair ?? formDraft }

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
        CustomDomains.selectionToSave(draft.domains, main: mainDomains, enabled: customDomainsEnabled)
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
                    if let message = draft.errorMessage {
                        MessageView(message: message, color: .red).padding()
                    }
                }
                .navigationTitle("Select Apps")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel", action: finish)
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done", action: save)
                            .fontWeight(.semibold)
                            .disabled(
                                editState.isBlocked || saveBlockedMessage != nil
                                    || (onSave != nil && draft.selection.isEmpty && (!showsDomains || filteredDomains.isEmpty))
                            )
                    }
                }
        }
        .editUnblockHost()
        .onChange(of: editState, initial: true) { _, state in
            guard state == .requiresUnblockAll else { return }
            switch draft.phase {
            case .waiting:
                failedRepair?.wrappedValue = draft.retry
            case .editing(let source):
                failedRepair?.wrappedValue = FailedSelectionRepair(
                    original: source, selection: draft.selection, domains: filteredDomains
                )
            case .finished:
                break
            }
            finish()
        }
        .onAppear(perform: prepare)
    }

    @ViewBuilder
    private var content: some View {
        @Bindable var draft = draft
        if hasContent {
            List {
                tokenSection(title: "Categories", tokens: sortedCategories)
                tokenSection(title: "Apps", tokens: sortedApps)
                tokenSection(title: "Websites", tokens: sortedDomains)
                if showsDomains {
                    CustomDomainsSubsetSection(available: mainDomains, selected: $draft.domains)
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
            draft.errorMessage = SelectionSaveResult.failureMessage
            return
        }
        if let onSave {
            if case .failed(let message) = onSave(draft.selection, filteredDomains) {
                draft.errorMessage = message
                return
            }
        } else {
            selection = draft.selection
            customDomains?.wrappedValue = filteredDomains
        }
        finish()
    }

    private func finish() {
        draft.phase = .finished
        dismiss()
    }

    private func prepare() {
        guard editState != .requiresUnblockAll else { return }
        if let mainSelection {
            sortedCategories = mainSelection.categoryTokens.sortedStably
            sortedApps = mainSelection.applicationTokens.sortedStably
            sortedDomains = mainSelection.webDomainTokens.sortedStably
        }
        guard case .waiting = draft.phase else { return }
        draft.phase = .editing(original)
        let retry = draft.retry?.restored(for: original, main: selectedApps.first)
        if let retry {
            draft.selection = retry.selection
        } else if let mainSelection, selection.isSubset(of: mainSelection) {
            draft.selection = selection
        }
        draft.domains = retry?.domains ?? original.customDomains
    }

    private func isSelected(_ token: some Hashable) -> Bool {
        if let app = token as? ApplicationToken {
            draft.selection.applicationTokens.contains(app)
        } else if let web = token as? WebDomainToken {
            draft.selection.webDomainTokens.contains(web)
        } else if let cat = token as? ActivityCategoryToken {
            draft.selection.categoryTokens.contains(cat)
        } else {
            false
        }
    }

    private func toggle(_ token: some Hashable) {
        if let app = token as? ApplicationToken {
            draft.selection.applicationTokens.toggle(app)
        } else if let web = token as? WebDomainToken {
            draft.selection.webDomainTokens.toggle(web)
        } else if let cat = token as? ActivityCategoryToken {
            draft.selection.categoryTokens.toggle(cat)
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
