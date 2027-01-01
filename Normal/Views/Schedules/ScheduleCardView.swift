import FamilyControls
import SwiftData
import SwiftUI

struct ScheduleCardView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(ScheduleService.self) private var scheduleService
    @EditAccess private var editState
    @Environment(ScreenTimeService.self) private var screenTimeService
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @Query private var allSchedules: [BlockSchedule]
    @Query private var keys: [Key]
    @Query private var selectedApps: [SelectedApps]
    @Query private var allSettings: [Settings]

    let schedule: BlockSchedule

    private var settings: Settings {
        allSettings.unwrapped
    }

    private var customDomains: [String] {
        settings.enableCustomDomains ? schedule.customDomains : []
    }

    @Binding var failedRepair: FailedSelectionRepair?

    @State private var isEditing = false
    @State private var repair: SelectionDraft?
    @State private var showDeleteConfirmation = false
    @State private var showToggleConfirmation = false
    @State private var error: Error?
    @State private var pendingReselectionError: Error?

    private var hasGlobalKey: Bool {
        Key.hasGlobalKey(in: keys)
    }

    private var mainSelection: SelectionConstraint {
        SelectionConstraint(main: selectedApps.first, customDomainsEnabled: settings.enableCustomDomains)
    }

    private var needsSync: Bool { mainSelection.needsSync(schedule) }

    private var blockedMessage: LocalizedStringKey? {
        BlockedMessage.managingSchedules(isBlocked: editState.isBlocked, hasGlobalKey: hasGlobalKey)
    }

    private var isLocked: Bool {
        blockedMessage != nil || needsSync
    }

    private var hasRetry: Bool {
        failedRepair?.matches(schedule.selection, domains: schedule.customDomains, websitesEnabled: settings.enableCustomDomains) == true
    }

    var body: some View {
        GlassCard {
            header
            timingRow
            weekdayChips
            tokenStrip
            if needsSync {
                syncWarningText
            }
            if hasRetry {
                InterruptedSelectionMessage(editState: editState, hasGlobalKey: hasGlobalKey, hasSelection: !mainSelection.isEmpty)
            }
        }
        .opacity((schedule.isEnabled && !isLocked) ? 1 : DS.Opacity.dim)
        .onTapGesture(perform: openCard)
        .editDeleteContextMenu(
            isDisabled: blockedMessage != nil,
            isDuplicateDisabled: isLocked,
            onEdit: openCard,
            onDuplicate: duplicateSchedule,
            onDelete: { showDeleteConfirmation = true }
        )
        .sheet(isPresented: $isEditing) {
            ScheduleFormSheet(existing: schedule)
        }
        .sheet(
            item: $repair,
            onDismiss: {
                if let pendingReselectionError {
                    error = pendingReselectionError
                    self.pendingReselectionError = nil
                }
            }
        ) { request in
            SelectAppsForGroupSheet(
                selection: .constant(schedule.selection),
                customDomains: .constant(schedule.customDomains),
                repair: request,
                failedRepair: $failedRepair,
                saveBlockedMessage: blockedMessage,
                onSave: commitReselection
            )
        }
        .alert(
            schedule.isEnabled ? "Disable Schedule?" : "Enable Schedule?",
            isPresented: $showToggleConfirmation
        ) {
            Button(
                schedule.isEnabled ? "Disable" : "Enable",
                role: schedule.isEnabled ? .destructive : nil,
                action: toggleEnabled
            )
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                schedule.isEnabled
                    ? "\(schedule.name) will stop running until you re-enable it."
                    : "\(schedule.name) will start running."
            )
        }
        .alert(
            "Schedule Notice",
            isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } }),
            presenting: error
        ) { _ in
            Button("OK", role: .cancel) {}
        } message: {
            Text($0.localizedDescription)
        }
        .deleteConfirmation(
            title: "Delete Schedule?",
            itemName: schedule.name,
            isPresented: $showDeleteConfirmation,
            onDelete: deleteSchedule
        )
    }

    @ViewBuilder
    private var header: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: DS.Spacing.xs) {
                HStack(alignment: .top) {
                    titleRow
                    Spacer()
                    enabledToggle
                }
                modeRow
            }
        } else {
            HStack {
                VStack(alignment: .leading, spacing: DS.Spacing.xs) {
                    titleRow
                    modeRow
                }
                Spacer()
                enabledToggle
            }
        }
    }

    private var modeRow: some View {
        AdaptiveStack(spacing: DS.Spacing.sm - 2) {
            InlineIconText(
                systemImage: schedule.shouldBlock ? "lock.fill" : "lock.open.fill",
                text: schedule.shouldBlock ? "Block" : "Unblock",
                tint: .blue
            )
            if !dynamicTypeSize.isAccessibilitySize {
                Text("\u{00B7}").foregroundStyle(.secondary)
            }
            InlineIconText(
                systemImage: schedule.isTimed ? "hourglass" : "infinity",
                text: schedule.isTimed ? "Timed" : "Permanent",
                tint: .secondary
            )
        }
    }

    private var titleRow: some View {
        AdaptiveStack(spacing: DS.Spacing.sm) {
            Text(schedule.name).font(.headline)
            if !schedule.isEnabled {
                Text("OFF")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, DS.Spacing.sm)
                    .padding(.vertical, DS.Spacing.xs - 2)
                    .background(.red, in: Capsule())
            }
        }
    }

    private var enabledToggle: some View {
        confirmingToggle
            .disabled(isLocked)
            .accessibilityIdentifier("schedule.enabledToggle")
    }

    @ViewBuilder
    private var confirmingToggle: some View {
        let toggle = Toggle(schedule.name, isOn: enabledBinding)
            .labelsHidden()
            .tint(.accentColor)
        if #available(iOS 18.0, *) {
            toggle
        } else {
            toggle.onTapGesture { showToggleConfirmation = true }
        }
    }

    private var timingRow: some View {
        AdaptiveStack(spacing: dynamicTypeSize.isAccessibilitySize ? DS.Spacing.xs : DS.Spacing.lg) {
            if schedule.isTimed {
                Label(
                    "\(schedule.formattedStartTime) \u{2013} \(schedule.formattedEndTime)",
                    systemImage: "clock"
                )
                .font(.subheadline)
                .foregroundStyle(.secondary)

                Label(schedule.formattedDuration, systemImage: "hourglass")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                Label("Starts \(schedule.formattedStartTime)", systemImage: "clock")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var weekdayChips: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: DS.Spacing.xs) {
                ForEach(schedule.weekdayLabels, id: \.self) { label in
                    Chip(text: label)
                        .fixedSize()
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("schedule.weekdayChips")

            WeekdayStrip(weekdays: schedule.weekdays)
                .dynamicTypeSize(...DynamicTypeSize.accessibility2)
                .accessibilityIdentifier("schedule.weekdayStrip")
        }
    }

    @ViewBuilder
    private var tokenStrip: some View {
        if !schedule.selection.allTokens.isEmpty || !customDomains.isEmpty {
            SelectionIconRow(
                tokens: schedule.selection.allTokens,
                customDomains: customDomains,
                maxCount: 6
            )
        }
    }

    private var syncWarningText: some View {
        Group {
            if schedule.isEnabled {
                Text("Some items are missing from App Select. Choose apps or websites again.")
            } else {
                Text("Schedule off. Choose apps or websites again, then turn the schedule on.")
            }
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
    }

    private var enabledBinding: Binding<Bool> {
        Binding(
            get: { schedule.isEnabled },
            set: { _ in showToggleConfirmation = true }
        )
    }

    private func openCard() {
        guard repair == nil else { return }
        if needsSync || hasRetry, blockedMessage == nil {
            repair = SelectionDraft(retry: failedRepair)
            failedRepair = nil
        } else {
            isEditing = true
        }
    }

    private func commitReselection(_ newSelection: FamilyActivitySelection, _ newDomains: [String]) -> SelectionSaveResult {
        guard blockedMessage == nil else {
            screenTimeService.notifyUpdate()
            return .failed()
        }
        do {
            try scheduleService.update(
                schedule,
                allSchedules: allSchedules,
                screenTimeService: screenTimeService, hasEditAccess: { blockedMessage == nil },
                edit: {
                    $0.selection = newSelection
                    $0.customDomains = newDomains
                })
        } catch let error as ScheduleRegistrationError where error != .tooManyActivities {
            return .failed(error.localizedDescription)
        } catch {
            pendingReselectionError = error
        }
        return .saved
    }

    private func toggleEnabled() {
        guard !isLocked else {
            screenTimeService.notifyUpdate()
            return
        }
        do {
            try scheduleService.toggleEnabled(
                schedule,
                allSchedules: allSchedules,
                screenTimeService: screenTimeService, hasEditAccess: { !isLocked }
            )
        } catch {
            self.error = error
        }
    }

    private func duplicateSchedule() {
        guard !isLocked else {
            screenTimeService.notifyUpdate()
            return
        }
        let ordered = allSchedules.sorted { $0.sortIndex < $1.sortIndex }
        let copy = schedule.duplicate(named: CopyNaming.name(for: schedule.name, existing: allSchedules.map(\.name)))
        withAnimation {
            modelContext.insert(copy)
            _ = SortIndexing.insert(copy, after: schedule, in: ordered, sortIndex: \.sortIndex)
        }
    }

    private func deleteSchedule() {
        guard blockedMessage == nil else {
            screenTimeService.notifyUpdate()
            return
        }
        let remaining = allSchedules.filter { $0.id != schedule.id }
        do {
            try scheduleService.remove(schedule, remaining: remaining, screenTimeService: screenTimeService, hasEditAccess: { blockedMessage == nil })
        } catch {
            self.error = error
        }
    }
}
