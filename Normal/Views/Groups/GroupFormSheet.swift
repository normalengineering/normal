import FamilyControls
import SwiftData
import SwiftUI

struct GroupFormSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @EditAccess private var editState
    @Environment(ScreenTimeService.self) private var screenTimeService
    @Environment(TimedUnblockService.self) private var timedUnblockService

    @Query private var allGroups: [AppGroup]
    @Query private var allSettings: [Settings]
    @Query private var selectedApps: [SelectedApps]
    @Query(sort: [SortDescriptor(\Key.sortIndex)]) private var allKeys: [Key]

    let existing: AppGroup?

    @State private var draft: DraftKeys?
    @State private var groupID: UUID
    @State private var name: String
    @State private var selection: FamilyActivitySelection
    @State private var customDomains: [String]
    @State private var durationOverride: DefaultOverride<TimedUnblockDuration>
    @State private var keyOverride: DefaultOverride<KeyType>
    @State private var isShowingAppSelectSheet = false
    @State private var showAddKey = false
    @State private var editingKeyID: UUID?
    @State private var showDeleteConfirmation = false
    @State private var unblockAlert: UnblockAlert?

    private var groupKeys: [Key] {
        draft?.keys ?? allKeys.filter { $0.groupID == groupID }
    }

    private var durations: [TimedUnblockDuration] {
        allSettings.first?.unblockDurations ?? TimedUnblockDuration.presets
    }

    private var groupKeyTypes: [KeyType] {
        let keys = allKeys.filter(\.isGlobal) + groupKeys
        return KeyType.allCases.filter { type in keys.contains { $0.type == type } }
    }

    private var isNew: Bool {
        existing == nil
    }

    private var hasGlobalKey: Bool {
        Key.hasGlobalKey(in: allKeys)
    }

    private var canManage: Bool {
        !editState.isBlocked && hasGlobalKey
    }

    private var isReadOnly: Bool {
        !canManage
    }

    private var customDomainsEnabled: Bool {
        allSettings.first?.enableCustomDomains ?? false
    }

    private var availableDomains: [String] {
        selectedApps.first?.customDomains ?? []
    }

    private var storedCustomDomains: [String] {
        CustomDomains.selectionToSave(customDomains, main: availableDomains, enabled: customDomainsEnabled)
    }

    private var effectiveCustomDomains: [String] {
        customDomainsEnabled ? storedCustomDomains : []
    }

    private var canSave: Bool {
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty else { return false }
        return selection.count > 0 || !effectiveCustomDomains.isEmpty
    }

    init(existing: AppGroup? = nil) {
        self.existing = existing
        _draft = State(initialValue: existing == nil ? DraftKeys() : nil)
        _groupID = State(initialValue: existing?.id ?? UUID())
        _name = State(initialValue: existing?.name ?? "")
        _selection = State(initialValue: existing?.selection ?? FamilyActivitySelection())
        _customDomains = State(initialValue: existing?.customDomains ?? [])
        _durationOverride = State(initialValue: existing?.durationOverride ?? .appDefault)
        _keyOverride = State(initialValue: existing?.keyOverride ?? .appDefault)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Name") {
                    if isReadOnly {
                        Text(name)
                    } else {
                        TextField("Group Name", text: $name)
                    }
                }

                Section("Apps to Block") {
                    if isReadOnly {
                        appsReadOnlyRow
                    } else {
                        Button(action: presentPicker) {
                            CountChevronRow(title: "Select Apps", count: selection.count)
                        }
                    }
                }

                if customDomainsEnabled {
                    Section {
                        CustomDomainsSubsetLink(
                            available: availableDomains,
                            selected: $customDomains,
                            isEditable: !isReadOnly,
                            disabledMessage: BlockedMessage.websites(editState, missingKey: BlockedMessage.noGlobalKeyForGroups)
                        )
                    }
                }

                unblockingSection

                if !groupKeys.isEmpty || !isReadOnly {
                    groupKeysSection
                }

                if !isNew, !isReadOnly {
                    Section {
                        Button(role: .destructive) {
                            showDeleteConfirmation = true
                        } label: {
                            Text("Delete Group")
                                .frame(maxWidth: .infinity)
                        }
                    }
                }
            }
            .navigationTitle(isReadOnly ? "Group" : (isNew ? "New Group" : "Edit Group"))
            .navigationBarTitleDisplayMode(.inline)
            .editProtectionBar(editState, unblockAllMessage: BlockedMessage.groups) {
                if let message = BlockedMessage.managingGroups(isBlocked: editState.isBlocked, hasGlobalKey: hasGlobalKey) {
                    FooterMessage(text: message)
                }
            }
            .toolbar {
                if isReadOnly {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done", action: saveDefaults).fontWeight(.semibold)
                    }
                } else {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(isNew ? "Save" : "Update", action: save)
                            .fontWeight(.semibold)
                            .disabled(!canSave || !canManage)
                    }
                }
            }
            .sheet(isPresented: $isShowingAppSelectSheet) {
                SelectAppsForGroupSheet(selection: $selection)
            }
            .sheet(isPresented: $showAddKey) {
                KeyFormSheet(groupID: groupID)
            }
            .editSheet(for: $editingKeyID, in: groupKeys) { key in
                KeyFormSheet(existing: key)
            }
            .deleteConfirmation(
                title: "Delete Group?",
                itemName: existing?.name ?? name,
                isPresented: $showDeleteConfirmation,
                onDelete: deleteGroup
            )
            .onChange(of: Key.existingLocationKind(in: allKeys)) { _, kind in
                if let kind { draft?.keys.removeAll { $0.type == .location && $0.radiusKind != kind } }
            }
        }
        .editUnblockHost()
        .unblockAlert($unblockAlert)
        .environment(draft)
    }

    private var appsReadOnlyRow: some View {
        NavigationLink {
            ViewOnlyAppsList(selection: selection)
        } label: {
            CountRow(title: "Apps", count: selection.count)
        }
    }

    private var groupKeyDeleteAction: ((IndexSet) -> Void)? {
        guard !editState.isBlocked else { return nil }
        return { offsets in
            let keys = groupKeys
            var edits = $editState
            edits.draft = draft
            unblockAlert = edits.delete(offsets.map { keys[$0] }).map(UnblockAlert.deleteFailed)
        }
    }

    private var unblockingSection: some View {
        UnblockingDefaultsSection(
            durationOverride: $durationOverride,
            keyOverride: $keyOverride,
            durations: durations,
            availableKeyTypes: groupKeyTypes,
            appDefaultDuration: allSettings.first?.defaultDuration,
            appDefaultKeyType: allSettings.first?.defaultKeyType,
            durationAccessibilityID: "groupForm.defaultDuration",
            keyAccessibilityID: "groupForm.defaultKey"
        )
    }

    private var groupKeysSection: some View {
        Section {
            ForEach(groupKeys) { key in
                GroupKeyRow(key: key, editingKeyID: $editingKeyID)
            }
            .onDelete(perform: groupKeyDeleteAction)
            if !isReadOnly {
                Button {
                    showAddKey = true
                } label: {
                    Label("Add Key", systemImage: "plus")
                }
                .disabled(!canManage)
            }
        } header: {
            Text("Group Keys (Optional)")
        } footer: {
            Text("Your global keys added in the Keys tab will still work to unblock this group. Keys added here only unblock this group.")
        }
    }

    private func deleteGroup() {
        guard let existing, hasGlobalKey else { return }
        let failure = $editState.checkedEdit { hasAccess in
            BlockActions.deleteGroup(
                existing,
                from: modelContext,
                timedUnblockService: timedUnblockService,
                screenTimeService: screenTimeService,
                hasEditAccess: { hasAccess() && hasGlobalKey }
            )
        }
        if let failure {
            unblockAlert = .deleteFailed(failure)
            return
        }
        dismiss()
    }

    private func presentPicker() {
        guard canManage else { return }
        screenTimeService.ifAuthorized {
            guard canManage else { return }
            isShowingAppSelectSheet = true
        }
    }

    private func applyDefaults(to group: AppGroup) {
        group.durationOverride = durationOverride
        group.keyOverride = keyOverride
    }

    private func saveDefaults() {
        if let existing, existing.durationOverride != durationOverride || existing.keyOverride != keyOverride {
            do {
                try existing.save(applyDefaults)
            } catch {
                unblockAlert = .groupSaveFailed(.unavailable)
                return
            }
        }
        dismiss()
    }

    private func save() {
        guard hasGlobalKey else { return }
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }

        guard let existing else {
            create(named: trimmed)
            return
        }
        let edit: (AppGroup) -> Void = {
            $0.name = trimmed
            applyDefaults(to: $0)
        }
        let failure: EditFailure?
        if existing.selection != selection || existing.customDomains != storedCustomDomains {
            let items = SelectionConstraint(
                selection: selection, customDomains: storedCustomDomains, customDomainsEnabled: customDomainsEnabled
            )
            failure = $editState.checkedEdit { hasAccess in
                BlockActions.saveGroupSelection(
                    items,
                    for: existing,
                    edit: edit,
                    timedUnblockService: timedUnblockService,
                    screenTimeService: screenTimeService,
                    hasEditAccess: { hasAccess() && hasGlobalKey }
                )
            }
        } else if existing.name != trimmed {
            failure = $editState.save(existing, edit)
        } else {
            saveDefaults()
            return
        }
        if let failure {
            unblockAlert = .groupSaveFailed(failure)
            return
        }
        dismiss()
    }

    private func create(named name: String) {
        let group = AppGroup(
            id: groupID,
            name: name,
            selection: selection,
            sortIndex: SortIndexing.nextIndex(after: allGroups, sortIndex: \.sortIndex),
            customDomains: storedCustomDomains
        )
        applyDefaults(to: group)
        let failure = $editState.checkedEdit { hasAccess in
            BlockActions.createGroup(
                group,
                keys: groupKeys,
                in: modelContext.container,
                customDomainsEnabled: customDomainsEnabled,
                timedUnblockService: timedUnblockService,
                screenTimeService: screenTimeService,
                hasEditAccess: { hasAccess() && hasGlobalKey }
            )
        }
        if let failure {
            unblockAlert = .groupSaveFailed(failure)
            return
        }
        dismiss()
    }
}
