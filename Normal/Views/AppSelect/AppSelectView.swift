import FamilyControls
import SwiftData
import SwiftUI

struct AppSelectView: View {
    @EditAccess private var standardAccess
    @EditAccess(purpose: .appPicker) private var editState
    @Environment(ScreenTimeService.self) private var screenTimeService
    @Environment(ScheduleService.self) private var scheduleService
    @Environment(TimedUnblockService.self) private var timedUnblockService
    @Environment(\.modelContext) private var modelContext

    @Query private var selectedApps: [SelectedApps]
    @Query private var appGroups: [AppGroup]
    @Query private var schedules: [BlockSchedule]
    @Query private var allSettings: [Settings]

    @State private var warning: SelectionChangeWarning?
    @State private var picker: PickerRequest?

    private struct PickerRequest: Identifiable {
        let id = UUID()
        let unblockOnSave: Bool
    }

    private var verified: Bool {
        if case .sessionActive = editState { return true }
        return false
    }

    private var editor: MainSelectionEditor {
        MainSelectionEditor(
            screenTime: screenTimeService, timers: timedUnblockService, scheduleService: scheduleService, schedules: schedules,
            hasEditAccess: { !standardAccess.isBlocked },
            verifiedPickerAccess: { verified })
    }

    private var selection: FamilyActivitySelection {
        mainSelection?.selection ?? FamilyActivitySelection()
    }

    private var customDomains: [String] { mainSelection?.customDomains ?? [] }
    @State private var unblockAlert: UnblockAlert?

    private var mainSelection: SelectedApps? {
        selectedApps.first
    }

    private var customDomainsEnabled: Bool {
        allSettings.first?.enableCustomDomains ?? false
    }

    private var effectiveCustomDomains: [String] {
        customDomainsEnabled ? customDomains : []
    }

    private var isAuthorized: Bool {
        screenTimeService.authorizationState == .authorized
    }

    private var footerText: Text? {
        if !isAuthorized {
            Text("Screen Time permission is required to select apps.")
        } else if !editState.isBlocked, mainSelection?.selection.isEmpty ?? true {
            Text("Selecting individual apps is recommended over categories for more granular control.")
        } else {
            nil
        }
    }

    private var selectionChangeWarning: SelectionChangeWarning? {
        if verified { return .unblockOnSave }
        return SelectionChangeWarning(hasGroups: !appGroups.isEmpty, hasSchedules: !schedules.isEmpty)
    }

    private var buttonTitle: LocalizedStringKey {
        (mainSelection?.selection.isEmpty ?? true) ? "Select Apps" : "Update Selected Apps"
    }

    var body: some View {
        NavigationStack {
            List {
                AppSelectLimitBannerView(
                    selection: selection,
                    customDomains: effectiveCustomDomains,
                    customDomainsEnabled: customDomainsEnabled
                )
                Section(header: Text("Selection"), footer: footerText) {
                    Button(buttonTitle, action: onUpdateSelectionButton)
                        .disabled(editState.isBlocked)

                    Text(verbatim: selection.selectedTokenCounts)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if customDomainsEnabled {
                    Section(footer: Text("Select websites to block in web browsers and apps that show web content.")) {
                        NavigationLink {
                            CustomDomainsEditor(
                                domains: Binding(get: { customDomains }, set: { save(selection, domains: $0) }),
                                otherItemCount: selection.count
                            )
                        } label: {
                            CountRow(title: "Custom Domains", count: customDomains.count)
                        }
                        .accessibilityIdentifier("appSelect.customDomainsLink")
                    }
                }
                SelectionListView(selection: selection)
            }
            .editProtectionBar(editState == .open ? standardAccess : editState, unblockAllMessage: "Unblock all apps to edit selection.")
            .navigationTitle("App Select")
            .settingsToolbar()
            .onAppear {
                if screenTimeService.isAuthorizedNow {
                    _ = editor.canOpenPicker()
                }
            }
            .alert(
                warning?.title ?? "",
                isPresented: Binding(get: { warning != nil }, set: { if !$0 { warning = nil } }),
                presenting: warning
            ) { notice in
                Button("Cancel", role: .cancel) {}
                Button("Continue", role: .destructive) {
                    presentPicker(unblockOnSave: notice == .unblockOnSave)
                }
            } message: { notice in
                Text(notice.message)
            }
            .sheet(item: $picker) { request in
                AppSelectionPicker(selection: selection) { next in
                    picker = nil
                    save(next, domains: customDomains, unblockOnSave: request.unblockOnSave)
                }
            }
            .onChange(of: editState) { _, state in
                if state.isBlocked || picker?.unblockOnSave != verified {
                    picker = nil
                    warning = nil
                }
            }
        }
        .unblockAlert($unblockAlert)
    }

    private func onUpdateSelectionButton() {
        guard !editState.isBlocked else { return }
        screenTimeService.ifAuthorized {
            guard let notice = selectionChangeWarning else {
                presentPicker(unblockOnSave: false)
                return
            }
            guard editor.canOpenPicker(unblockOnSave: notice == .unblockOnSave) else {
                unblockAlert = .updateFailed
                return
            }
            warning = notice
        }
    }

    private func presentPicker(unblockOnSave: Bool) {
        guard screenTimeService.isAuthorizedNow, verified == unblockOnSave,
            editor.canOpenPicker(unblockOnSave: unblockOnSave)
        else {
            unblockAlert = .updateFailed
            return
        }
        picker = PickerRequest(unblockOnSave: unblockOnSave)
    }

    private func save(_ next: FamilyActivitySelection, domains: [String], unblockOnSave: Bool = false) {
        guard next != selection || domains != customDomains else { return }
        guard next == selection || screenTimeService.isAuthorizedNow else {
            unblockAlert = .updateFailed
            return
        }
        let main = mainSelection ?? SelectedApps(selection: selection)
        let inserting = main.modelContext == nil
        if inserting { modelContext.insert(main) }
        guard editor.save(main, selection: next, domains: domains, settings: allSettings.unwrapped, unblockOnSave: unblockOnSave) else {
            if inserting, modelContext.insertedModelsArray.contains(where: { $0 === main }) {
                modelContext.delete(main)
            }
            unblockAlert = .updateFailed
            return
        }
        if unblockOnSave { BlockActions.playHaptic() }
    }
}

private struct AppSelectionPicker: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft: FamilyActivitySelection
    let selection: FamilyActivitySelection
    let onSave: (FamilyActivitySelection) -> Void

    init(selection: FamilyActivitySelection, onSave: @escaping (FamilyActivitySelection) -> Void) {
        self.selection = selection
        self.onSave = onSave
        _draft = State(initialValue: selection)
    }

    var body: some View {
        NavigationStack {
            FamilyActivityPicker(selection: $draft)
                .navigationTitle("App Select")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") { onSave(draft) }
                            .disabled(draft.hasSameTokens(as: selection))
                    }
                }
        }
    }
}

enum SelectionChangeWarning: Equatable {
    case unblockOnSave
    case groups
    case schedules
    case groupsAndSchedules

    init?(hasGroups: Bool, hasSchedules: Bool) {
        switch (hasGroups, hasSchedules) {
        case (true, true): self = .groupsAndSchedules
        case (true, false): self = .groups
        case (false, true): self = .schedules
        case (false, false): return nil
        }
    }

    var title: LocalizedStringKey {
        switch self {
        case .unblockOnSave: "Saving will unblock all apps"
        case .groups: "Selection may affect existing groups"
        case .schedules: "Selection may affect existing schedules"
        case .groupsAndSchedules: "Selection may affect existing groups and schedules"
        }
    }

    var message: LocalizedStringKey {
        switch self {
        case .unblockOnSave:
            "Saving also unblocks websites and ends all breaks. iOS may change how it identifies your apps. Affected schedules turn off. You may need to select apps again in groups and schedules. Max Daily Limits still apply."
        case .groups:
            "iOS may change how it identifies all your apps. Group blocks can end for apps that iOS no longer recognizes. Choose those apps again in your groups."
        case .schedules:
            "iOS may change how it identifies all your apps. Affected schedules turn off immediately, even during a break. Apps may block again."
        case .groupsAndSchedules:
            "iOS may change how it identifies all your apps. Group blocks can end for apps that iOS no longer recognizes. Affected schedules turn off immediately. Apps may block again."
        }
    }
}
