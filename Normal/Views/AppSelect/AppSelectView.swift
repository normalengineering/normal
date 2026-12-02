import FamilyControls
import SwiftData
import SwiftUI

struct AppSelectView: View {
    @Environment(ScreenTimeService.self) private var screenTimeService
    @Environment(TimedUnblockService.self) private var timedUnblockService
    @Environment(ScheduleService.self) private var scheduleService
    @Environment(\.modelContext) private var modelContext
    @EditAccess private var editAccess

    @Query private var selectedApps: [SelectedApps]
    @Query private var appGroups: [AppGroup]
    @Query private var schedules: [BlockSchedule]
    @Query private var allSettings: [Settings]

    @State private var pendingSelectionWarning: SelectionChangeWarning?
    @State private var showSaveErrorAlert = false
    @State private var showReblockAfterEditAlert = false
    @State private var shouldPromptReblockAfterPicker = false
    @State private var unblockAlert: UnblockAlert?
    @State private var isFamilyActivityPickerPresented = false
    @State private var selection = FamilyActivitySelection()
    @State private var customDomains: [String] = []

    private var settings: Settings {
        allSettings.unwrapped
    }

    private var mainSelection: SelectedApps? {
        selectedApps.first
    }

    private var customDomainsEnabled: Bool {
        settings.enableCustomDomains
    }

    private var effectiveCustomDomains: [String] {
        customDomainsEnabled ? customDomains : []
    }

    private var isEditBlocked: Bool {
        editAccess.isBlocked
    }

    private var hasActiveShields: Bool {
        screenTimeService.activeShieldCount() > 0
    }

    private var isAuthorized: Bool {
        screenTimeService.authorizationState == .authorized
    }

    private var footerText: Text? {
        if !isAuthorized {
            Text("Screen Time permission is required to select apps.")
        } else if !isEditBlocked, hasActiveShields {
            Text("Changing your app list will unblock all apps first.")
        } else if !isEditBlocked, mainSelection?.selection.isEmpty ?? true {
            Text("Selecting individual apps is recommended over categories for more granular control.")
        } else {
            nil
        }
    }

    private var currentSelectionWarning: SelectionChangeWarning? {
        SelectionChangeWarning(
            hasGroups: !appGroups.isEmpty,
            hasSchedules: !schedules.isEmpty,
            unblocksActiveShields: hasActiveShields
        )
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
                        .disabled(isEditBlocked)

                    Text(verbatim: selection.selectedTokenCounts)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if customDomainsEnabled {
                    Section(footer: Text("Select websites to block in web browsers and apps that show web content.")) {
                        NavigationLink {
                            CustomDomainsEditor(
                                domains: $customDomains,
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
            .editProtectionBar(unblockAllMessage: "Unblock all apps to edit selection.")
            .navigationTitle("App Select")
            .settingsToolbar()
            .alert(
                pendingSelectionWarning?.title ?? "",
                isPresented: Binding(
                    get: { pendingSelectionWarning != nil },
                    set: { if !$0 { pendingSelectionWarning = nil } }
                ),
                presenting: pendingSelectionWarning
            ) { warning in
                Button("Cancel", role: .cancel) {}
                Button(warning.confirmButtonTitle, role: .destructive) {
                    confirmSelectionEdit(for: warning)
                }
            } message: { warning in
                Text(warning.message)
            }
            .alert("Block Apps Again?", isPresented: $showReblockAfterEditAlert) {
                Button("Not Now", role: .cancel) {}
                Button("Block All", action: reblockAfterEdit)
            } message: {
                Text("Your apps were unblocked so you could update your app list.")
            }
            .alert("Couldn't Save Selection", isPresented: $showSaveErrorAlert) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Couldn't update your selection right now. Please try again.")
            }
            .unblockAlert($unblockAlert)
            .familyActivityPicker(isPresented: $isFamilyActivityPickerPresented, selection: $selection)
            .onAppear {
                if let mainSelection {
                    selection = mainSelection.selection
                    customDomains = mainSelection.customDomains
                }
            }
            .onChange(of: isFamilyActivityPickerPresented) { wasPresented, isPresented in
                guard wasPresented, !isPresented, shouldPromptReblockAfterPicker else { return }
                shouldPromptReblockAfterPicker = false
                Task { @MainActor in
                    await Task.yield()
                    guard !showSaveErrorAlert, unblockAlert == nil else { return }
                    guard let currentMain = mainSelection,
                        currentMain.hasItemsToBlock(customDomainsEnabled: customDomainsEnabled)
                    else { return }
                    let domains = customDomainsEnabled ? currentMain.customDomains : []
                    guard screenTimeService.blockStatus(selection: currentMain.selection, customDomains: domains) != .all
                    else { return }
                    showReblockAfterEditAlert = true
                }
            }
            .onChange(of: selection, persistSelection)
            .onChange(of: customDomains, persistCustomDomains)
        }
    }

    private func onUpdateSelectionButton() {
        guard !isEditBlocked else { return }
        screenTimeService.ifAuthorized {
            guard !isEditBlocked else { return }
            if let warning = currentSelectionWarning {
                pendingSelectionWarning = warning
            } else {
                isFamilyActivityPickerPresented = true
            }
        }
    }

    private func confirmSelectionEdit(for warning: SelectionChangeWarning) {
        guard !isEditBlocked else { return }
        if !warning.unblocksActiveShields, hasActiveShields {
            Task { @MainActor in
                await Task.yield()
                guard !isEditBlocked else { return }
                pendingSelectionWarning = SelectionChangeWarning(
                    hasGroups: !appGroups.isEmpty,
                    hasSchedules: !schedules.isEmpty,
                    unblocksActiveShields: hasActiveShields
                )
            }
            return
        }
        if warning.unblocksActiveShields, hasActiveShields {
            do {
                guard
                    try BlockActions.unblockForAppSelectionEdit(
                        editAccess: editAccess,
                        settings: settings,
                        screenTimeService: screenTimeService,
                        timedUnblockService: timedUnblockService
                    )
                else { return }
                shouldPromptReblockAfterPicker = true
            } catch {
                unblockAlert = .failed(error)
                return
            }
        }
        isFamilyActivityPickerPresented = true
    }

    private func reblockAfterEdit() {
        guard let mainSelection,
            mainSelection.hasItemsToBlock(customDomainsEnabled: customDomainsEnabled)
        else { return }
        BlockActions.blockAll(
            mainSelection: mainSelection,
            settings: settings,
            screenTimeService: screenTimeService,
            timedUnblockService: timedUnblockService
        )
    }

    private func persistSelection(_: FamilyActivitySelection, _ new: FamilyActivitySelection) {
        let storedSelection = mainSelection?.selection ?? FamilyActivitySelection()
        guard new != storedSelection else { return }
        guard !isEditBlocked else {
            selection = storedSelection
            return
        }
        commitMainSelection(
            selection: new,
            customDomains: mainSelection?.customDomains ?? customDomains
        )
    }

    private func persistCustomDomains(_: [String], _ new: [String]) {
        let storedDomains = mainSelection?.customDomains ?? []
        guard new != storedDomains else { return }
        if isEditBlocked {
            let storedSet = Set(storedDomains.compactMap(DomainNormalizer.normalize))
            let newSet = Set(new.compactMap(DomainNormalizer.normalize))
            guard storedSet.isSubset(of: newSet) else {
                customDomains = storedDomains
                return
            }
        }
        commitMainSelection(
            selection: mainSelection?.selection ?? selection,
            customDomains: new
        )
    }

    private func commitMainSelection(selection nextSelection: FamilyActivitySelection, customDomains nextDomains: [String]) {
        let storedSelection = mainSelection?.selection ?? FamilyActivitySelection()
        let storedDomains = mainSelection?.customDomains ?? []
        guard
            BlockActions.updateMainSelection(
                from: storedSelection,
                oldCustomDomains: storedDomains,
                to: nextSelection,
                newCustomDomains: nextDomains,
                schedules: schedules,
                settings: settings,
                screenTimeService: screenTimeService,
                timedUnblockService: timedUnblockService,
                scheduleService: scheduleService
            )
        else {
            selection = storedSelection
            customDomains = storedDomains
            showSaveErrorAlert = true
            return
        }
        if let existing = mainSelection {
            existing.selection = nextSelection
            existing.customDomains = nextDomains
            existing.lastUpdated = .now
        } else {
            modelContext.insert(SelectedApps(selection: nextSelection, customDomains: nextDomains))
        }
    }
}

enum SelectionChangeWarning: Equatable {
    case groups
    case schedules
    case groupsAndSchedules
    case unblockAll
    case unblockAllAndGroups
    case unblockAllAndSchedules
    case unblockAllAndGroupsAndSchedules

    init?(hasGroups: Bool, hasSchedules: Bool, unblocksActiveShields: Bool = false) {
        switch (unblocksActiveShields, hasGroups, hasSchedules) {
        case (false, true, true): self = .groupsAndSchedules
        case (false, true, false): self = .groups
        case (false, false, true): self = .schedules
        case (false, false, false): return nil
        case (true, true, true): self = .unblockAllAndGroupsAndSchedules
        case (true, true, false): self = .unblockAllAndGroups
        case (true, false, true): self = .unblockAllAndSchedules
        case (true, false, false): self = .unblockAll
        }
    }

    var unblocksActiveShields: Bool {
        switch self {
        case .groups, .schedules, .groupsAndSchedules:
            false
        case .unblockAll, .unblockAllAndGroups, .unblockAllAndSchedules, .unblockAllAndGroupsAndSchedules:
            true
        }
    }

    var title: LocalizedStringKey {
        switch self {
        case .groups: "Selection may affect existing groups"
        case .schedules: "Selection may affect existing schedules"
        case .groupsAndSchedules: "Selection may affect existing groups and schedules"
        case .unblockAll, .unblockAllAndGroups, .unblockAllAndSchedules, .unblockAllAndGroupsAndSchedules:
            "Unblock All Apps to Edit?"
        }
    }

    var confirmButtonTitle: LocalizedStringKey {
        unblocksActiveShields ? "Unblock & Continue" : "Continue"
    }

    var message: LocalizedStringKey {
        switch self {
        case .groups:
            "Groups that use apps you remove will need updating. Until then, their cards are locked."
        case .schedules:
            "Schedules that use apps you remove will need updating. Until then, their cards are locked."
        case .groupsAndSchedules:
            "Groups and schedules that use apps you remove will need updating. Until then, their cards are locked."
        case .unblockAll:
            "Changing your app list will unblock all apps first. Remember to block them again after."
        case .unblockAllAndGroups:
            "Changing your app list will unblock all apps first. Remember to block them again after. Groups that use apps you remove will need updating."
        case .unblockAllAndSchedules:
            "Changing your app list will unblock all apps first. Remember to block them again after. Schedules that use apps you remove will need updating."
        case .unblockAllAndGroupsAndSchedules:
            "Changing your app list will unblock all apps first. Remember to block them again after. Groups and schedules that use apps you remove will need updating."
        }
    }
}
