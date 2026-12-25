import FamilyControls
import SwiftData
import SwiftUI

struct ScheduleCardView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(ScheduleService.self) private var scheduleService
    @Environment(ScreenTimeService.self) private var screenTimeService
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @Query private var allSchedules: [BlockSchedule]
    @Query private var keys: [Key]
    @Query private var selectedApps: [SelectedApps]
    @Query private var allSettings: [Settings]

    let schedule: BlockSchedule

    private var customDomains: [String] {
        (allSettings.first?.enableCustomDomains ?? false) ? schedule.customDomains : []
    }

    @State private var isEditing = false
    @State private var isReselecting = false
    @State private var newSelection = FamilyActivitySelection()
    @State private var newCustomDomains: [String] = []
    @State private var showEnableQuestion = false
    @State private var showDeleteConfirmation = false
    @State private var showToggleConfirmation = false
    @State private var error: Error?

    private var isBlocked: Bool {
        screenTimeService.activeShieldCount() > 0
    }

    private var hasGlobalKey: Bool {
        Key.hasGlobalKey(in: keys)
    }

    private var needsSync: Bool {
        !schedule.isInSync(with: selectedApps.first, settings: allSettings.first)
    }

    private var isReadOnly: Bool {
        isBlocked || !hasGlobalKey
    }

    private var isLocked: Bool {
        isReadOnly || needsSync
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
        }
        .opacity((schedule.isEnabled && !isLocked) ? 1 : DS.Opacity.dim)
        .onTapGesture {
            if needsSync, !isBlocked || !scheduleService.isHoldingBlock(schedule) {
                startReselecting()
            } else if !isLocked || isBlocked {
                isEditing = true
            }
        }
        .editDeleteContextMenu(
            isDisabled: isReadOnly,
            isDuplicateDisabled: needsSync,
            onEdit: {
                if needsSync {
                    startReselecting()
                } else {
                    isEditing = true
                }
            },
            onDuplicate: duplicateSchedule,
            onDelete: { showDeleteConfirmation = true }
        )
        .sheet(isPresented: $isEditing) {
            ScheduleFormSheet(existing: schedule)
        }
        .sheet(isPresented: $isReselecting) {
            SelectAppsForGroupSheet(
                selection: $newSelection,
                customDomains: $newCustomDomains,
                onDone: askToEnable
            )
            .alert("Do you want to enable this schedule?", isPresented: $showEnableQuestion) {
                Button(schedule.isEnabled ? "Disable" : "Keep Disabled") { finishReselecting(isEnabled: false) }
                Button(schedule.isEnabled ? "Re-enable" : "Enable") { finishReselecting(isEnabled: true) }
            }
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
        Toggle("", isOn: enabledBinding)
            .labelsHidden()
            .tint(.accentColor)
            .disabled(isLocked)
            .accessibilityIdentifier("schedule.enabledToggle")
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
        Text("Your selection changed. This schedule won't run until you re-select its apps or domains.")
            .font(.subheadline)
            .foregroundStyle(.secondary)
    }

    private var enabledBinding: Binding<Bool> {
        Binding(
            get: { schedule.isEnabled },
            set: { _ in showToggleConfirmation = true }
        )
    }

    private func startReselecting() {
        newSelection = schedule.selection
        newCustomDomains = schedule.customDomains
        isReselecting = true
    }

    private func askToEnable() {
        if schedule.isEnabled || !isReadOnly {
            showEnableQuestion = true
        } else {
            finishReselecting(isEnabled: false)
        }
    }

    private func finishReselecting(isEnabled: Bool) {
        try? scheduleService.reselect(
            schedule,
            selection: newSelection,
            customDomains: newCustomDomains,
            isEnabled: isEnabled,
            allSchedules: allSchedules,
            screenTimeService: screenTimeService
        )
        isReselecting = false
    }

    private func toggleEnabled() {
        do {
            try scheduleService.toggleEnabled(
                schedule,
                allSchedules: allSchedules,
                screenTimeService: screenTimeService
            )
        } catch {
            self.error = error
        }
    }

    private func duplicateSchedule() {
        let ordered = allSchedules.sorted { $0.sortIndex < $1.sortIndex }
        let copy = schedule.duplicate(named: CopyNaming.name(for: schedule.name, existing: allSchedules.map(\.name)))
        withAnimation {
            modelContext.insert(copy)
            let reordered = SortIndexing.insert(copy, after: schedule, in: ordered, sortIndex: \.sortIndex)
            scheduleService.syncAllToSharedStore(reordered, screenTimeService: screenTimeService)
        }
    }

    private func deleteSchedule() {
        let remaining = allSchedules.filter { $0.id != schedule.id }
        scheduleService.remove(schedule, remaining: remaining, screenTimeService: screenTimeService)
        modelContext.delete(schedule)
    }
}
