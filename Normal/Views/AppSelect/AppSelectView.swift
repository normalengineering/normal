import FamilyControls
import SwiftData
import SwiftUI

struct AppSelectView: View {
    @EditAccess private var editState
    @Environment(ScreenTimeService.self) private var screenTimeService
    @Environment(ScheduleService.self) private var scheduleService
    @Environment(TimedUnblockService.self) private var timedUnblockService
    @Environment(\.modelContext) private var modelContext

    @Query private var selectedApps: [SelectedApps]
    @Query private var appGroups: [AppGroup]
    @Query private var schedules: [BlockSchedule]
    @Query private var allSettings: [Settings]

    @State private var showSelectionChangeAlert = false
    @State private var isFamilyActivityPickerPresented = false
    private var editor: MainSelectionEditor {
        MainSelectionEditor(
            screenTime: screenTimeService, timers: timedUnblockService, scheduleService: scheduleService, schedules: schedules,
            hasEditAccess: { !editState.isBlocked })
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
        SelectionChangeWarning(hasGroups: !appGroups.isEmpty, hasSchedules: !schedules.isEmpty)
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
            .editProtectionBar(editState, unblockAllMessage: "Unblock all apps to edit selection.")
            .navigationTitle("App Select")
            .settingsToolbar()
            .onAppear {
                if screenTimeService.isAuthorizedNow {
                    _ = editor.canOpenPicker()
                }
            }
            .alert(selectionChangeWarning?.title ?? "", isPresented: $showSelectionChangeAlert) {
                Button("Cancel", role: .cancel) {}
                Button("Continue", role: .destructive) {
                    presentPicker()
                }
            } message: {
                if let selectionChangeWarning {
                    Text(selectionChangeWarning.message)
                }
            }
            .familyActivityPicker(
                isPresented: $isFamilyActivityPickerPresented,
                selection: Binding(get: { selection }, set: { save($0, domains: customDomains) })
            )
            .onChange(of: editState.isBlocked) { _, blocked in
                if blocked {
                    showSelectionChangeAlert = false
                    isFamilyActivityPickerPresented = false
                }
            }
        }
        .unblockAlert($unblockAlert)
    }

    private func onUpdateSelectionButton() {
        guard !editState.isBlocked else { return }
        screenTimeService.ifAuthorized {
            guard selectionChangeWarning != nil else {
                presentPicker()
                return
            }
            guard editor.canOpenPicker() else {
                unblockAlert = .updateFailed
                return
            }
            showSelectionChangeAlert = true
        }
    }

    private func presentPicker() {
        guard screenTimeService.isAuthorizedNow, editor.canOpenPicker() else {
            unblockAlert = .updateFailed
            return
        }
        isFamilyActivityPickerPresented = true
    }

    private func save(_ next: FamilyActivitySelection, domains: [String]) {
        guard next != selection || domains != customDomains else { return }
        guard next == selection || screenTimeService.isAuthorizedNow else {
            unblockAlert = .updateFailed
            return
        }
        let main = mainSelection ?? SelectedApps(selection: selection)
        let inserting = main.modelContext == nil
        if inserting { modelContext.insert(main) }
        guard editor.save(main, selection: next, domains: domains, settings: allSettings.unwrapped) else {
            if inserting, modelContext.insertedModelsArray.contains(where: { $0 === main }) {
                modelContext.delete(main)
            }
            unblockAlert = .updateFailed
            return
        }
    }
}

enum SelectionChangeWarning: Equatable {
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
        case .groups: "Selection may affect existing groups"
        case .schedules: "Selection may affect existing schedules"
        case .groupsAndSchedules: "Selection may affect existing groups and schedules"
        }
    }

    var message: LocalizedStringKey {
        switch self {
        case .groups:
            "iOS may change how it identifies all your apps. Group blocks can end for apps that iOS no longer recognizes. Choose those apps again in your groups."
        case .schedules:
            "iOS may change how it identifies all your apps. Affected schedules turn off immediately, even during a break. Apps may block again."
        case .groupsAndSchedules:
            "iOS may change how it identifies all your apps. Group blocks can end for apps that iOS no longer recognizes. Affected schedules turn off immediately. Apps may block again."
        }
    }
}
