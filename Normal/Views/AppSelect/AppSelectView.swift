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
    @Query private var usageLimits: [UsageLimit]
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
        if verified {
            return .unblockOnSave(hasGroups: !appGroups.isEmpty, hasSchedules: !schedules.isEmpty, hasLimits: !usageLimits.isEmpty)
        }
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
                    dailyLimits: usageLimits.reduce(FamilyActivitySelection()) { $0.union($1.selection) }
                )
                Section(header: Text("Selection"), footer: footerText) {
                    Button(buttonTitle, action: onUpdateSelectionButton)
                        .disabled(editState.isBlocked)

                    Text(verbatim: selection.selectedTokenCounts)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if customDomainsEnabled {
                    Section {
                        NavigationLink {
                            CustomDomainsEditor(
                                domains: Binding(get: { customDomains }, set: { save(selection, domains: $0) })
                            )
                        } label: {
                            CountRow(title: "Custom Domains", count: customDomains.count)
                        }
                        .accessibilityIdentifier("appSelect.customDomainsLink")
                    } footer: {
                        if let warning = CustomDomains.limitWarning(count: customDomains.count) {
                            Text(warning).foregroundStyle(.orange)
                        } else {
                            Text("Select websites to block in web browsers and apps that show web content.")
                        }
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
                    presentPicker(unblockOnSave: notice.unblocksOnSave)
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
            guard editor.canOpenPicker(unblockOnSave: notice.unblocksOnSave) else {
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
    case unblockOnSave(hasGroups: Bool, hasSchedules: Bool, hasLimits: Bool)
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

    var unblocksOnSave: Bool {
        if case .unblockOnSave = self { return true }
        return false
    }

    var title: LocalizedStringKey {
        switch self {
        case .unblockOnSave: "Update selected apps?"
        case .groups: "Selection may affect existing groups"
        case .schedules: "Selection may affect existing schedules"
        case .groupsAndSchedules: "Selection may affect existing groups and schedules"
        }
    }

    var message: String {
        switch self {
        case .unblockOnSave(let hasGroups, let hasSchedules, let hasLimits):
            var sentences = [String(localized: "Saving changes will unblock all apps and websites and end all breaks.")]
            switch (hasGroups, hasSchedules) {
            case (true, true): sentences.append(String(localized: "Groups and schedules may need updating."))
            case (true, false): sentences.append(String(localized: "Groups may need updating."))
            case (false, true): sentences.append(String(localized: "Schedules may need updating."))
            case (false, false): break
            }
            if hasLimits { sentences.append(String(localized: "Max Daily Limits still apply.")) }
            return sentences.joined(separator: " ")
        case .groups:
            return String(
                localized:
                    "iOS may change how it identifies all your apps. Group blocks can end for apps that iOS no longer recognizes. Choose those apps again in your groups."
            )
        case .schedules:
            return String(
                localized:
                    "iOS may change how it identifies all your apps. Affected schedules turn off immediately, even during a break. Apps may block again."
            )
        case .groupsAndSchedules:
            return String(
                localized:
                    "iOS may change how it identifies all your apps. Group blocks can end for apps that iOS no longer recognizes. Affected schedules turn off immediately. Apps may block again."
            )
        }
    }
}
