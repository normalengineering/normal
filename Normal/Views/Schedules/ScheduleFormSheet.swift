import FamilyControls
import SwiftData
import SwiftUI

struct ScheduleFormSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.modelContext) private var modelContext
    @Environment(ScheduleService.self) private var scheduleService
    @EditAccess private var editState
    @Environment(ScreenTimeService.self) private var screenTimeService

    @Query private var allSchedules: [BlockSchedule]
    @Query private var allSettings: [Settings]
    @Query private var selectedApps: [SelectedApps]
    @Query private var keys: [Key]

    let existing: BlockSchedule?

    @State private var name: String
    @State private var selection: FamilyActivitySelection
    @State private var startTime: Date
    @State private var endTime: Date
    @State private var selectedWeekdays: Set<Int>
    @State private var shouldBlock: Bool
    @State private var isTimed: Bool
    @State private var isEnabled: Bool
    @State private var customDomains: [String]
    @State private var isShowingAppSelect = false
    @State private var error: Error?
    @State private var showDeleteConfirmation = false
    @State private var inserted: BlockSchedule?

    private var isNew: Bool {
        existing == nil
    }

    private var isReadOnly: Bool {
        blockedMessage != nil
    }

    private var isDurationTooShort: Bool {
        isTimed && computedDurationMinutes < BlockSchedule.minimumDurationMinutes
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

    private var displayedDomains: [String] {
        if isReadOnly, CustomDomains.needsResync(customDomains, main: availableDomains) {
            return customDomains
        }
        return availableDomains
    }

    private var effectiveCustomDomains: [String] {
        customDomainsEnabled ? storedCustomDomains : []
    }

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty
            && (selection.count > 0 || !effectiveCustomDomains.isEmpty)
            && !selectedWeekdays.isEmpty
            && !isDurationTooShort
    }

    private var computedDurationMinutes: Int {
        let startComps = Calendar.current.dateComponents([.hour, .minute], from: startTime)
        let endComps = Calendar.current.dateComponents([.hour, .minute], from: endTime)
        let startMin = (startComps.hour ?? 0) * 60 + (startComps.minute ?? 0)
        let endMin = (endComps.hour ?? 0) * 60 + (endComps.minute ?? 0)
        let diff = endMin - startMin
        return diff > 0 ? diff : diff + (24 * 60)
    }

    init(existing: BlockSchedule? = nil) {
        self.existing = existing
        _name = State(initialValue: existing?.name ?? "")
        _selection = State(initialValue: existing?.selection ?? FamilyActivitySelection())
        _selectedWeekdays = State(initialValue: existing?.weekdays ?? Set(2...6))
        _shouldBlock = State(initialValue: existing?.shouldBlock ?? false)
        _isTimed = State(initialValue: existing?.isTimed ?? true)
        _isEnabled = State(initialValue: existing?.isEnabled ?? false)
        _customDomains = State(initialValue: existing?.customDomains ?? [])

        var startComponents = DateComponents()
        startComponents.hour = existing?.startHour ?? 9
        startComponents.minute = existing?.startMinute ?? 0
        let start = Calendar.current.date(from: startComponents) ?? .now
        _startTime = State(initialValue: start)

        let initialDuration = existing?.durationMinutes ?? 60
        let end = Calendar.current.date(byAdding: .minute, value: initialDuration, to: start) ?? start
        _endTime = State(initialValue: end)
    }

    var body: some View {
        NavigationStack {
            Form {
                if !isNew {
                    statusSection.disabled(isReadOnly)
                }
                nameSection.disabled(isReadOnly)
                appSection
                if customDomainsEnabled {
                    Section {
                        CustomDomainsSubsetLink(
                            available: displayedDomains,
                            selected: $customDomains,
                            isEditable: !isReadOnly,
                            disabledMessage: BlockedMessage.websites(editState, missingKey: BlockedMessage.noGlobalKeyForSchedules)
                        )
                    }
                }
                modeSection.disabled(isReadOnly)
                timingSection.disabled(isReadOnly)
                timeSection.disabled(isReadOnly)
                weekdaySection.disabled(isReadOnly)
                errorSection
                if !isNew, !isReadOnly {
                    deleteSection.disabled(!hasGlobalKey)
                }
            }
            .onChange(of: existing?.isEnabled) { _, enabled in
                if enabled == false { isEnabled = false }
            }
            .navigationTitle(isNew ? "New Schedule" : (isReadOnly ? "Schedule" : "Edit Schedule"))
            .navigationBarTitleDisplayMode(.inline)
            .editProtectionBar(editState, unblockAllMessage: BlockedMessage.schedules) {
                if let message = blockedMessage {
                    FooterMessage(text: message)
                }
            }
            .toolbar {
                if isReadOnly, !isNew {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }.fontWeight(.semibold)
                    }
                } else {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(isNew ? "Save" : "Update", action: save)
                            .fontWeight(.semibold)
                            .disabled(!canSave || blockedMessage != nil)
                    }
                }
            }
            .sheet(isPresented: $isShowingAppSelect) {
                SelectAppsForGroupSheet(selection: $selection)
            }
            .deleteConfirmation(
                title: "Delete Schedule?",
                itemName: existing?.name ?? name,
                isPresented: $showDeleteConfirmation,
                onDelete: deleteSchedule
            )
        }
        .editUnblockHost()
    }

    private var deleteSection: some View {
        Section {
            Button(role: .destructive) {
                showDeleteConfirmation = true
            } label: {
                Text("Delete Schedule")
                    .frame(maxWidth: .infinity)
            }
        }
    }

    private var nameSection: some View {
        Section("Name") {
            TextField("e.g. Work Hours", text: $name)
                .accessibilityIdentifier("schedule.nameField")
        }
    }

    private var appSection: some View {
        Section("Apps") {
            if isReadOnly {
                NavigationLink {
                    ViewOnlyAppsList(selection: selection)
                } label: {
                    CountRow(title: "Apps", count: selection.count)
                }
            } else {
                Button(action: presentPicker) {
                    CountChevronRow(title: "Select Apps", count: selection.count)
                }
            }
        }
    }

    private var modeSection: some View {
        Section {
            Picker("Mode", selection: $shouldBlock) {
                Label("Unblock", systemImage: "lock.open.fill").tag(false)
                Label("Block", systemImage: "lock.fill").tag(true)
            }
            .pickerStyle(.segmented)
        } header: {
            Text("Action")
        } footer: {
            Text(
                shouldBlock
                    ? "Selected apps will be blocked when the schedule activates."
                    : "Selected apps will be unblocked when the schedule activates."
            )
        }
    }

    private var timingSection: some View {
        Section {
            Picker("Timing", selection: $isTimed) {
                Text("Timed").tag(true)
                Text("Permanent").tag(false)
            }
            .pickerStyle(.segmented)
        } header: {
            Text("Duration Type")
        } footer: {
            Text(
                isTimed
                    ? "The action will automatically reverse after the duration ends."
                    : "The action will persist until you manually change it."
            )
        }
    }

    @ViewBuilder
    private func timeRow(_ title: LocalizedStringKey, selection: Binding<Date>) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: DS.Spacing.sm) {
                Text(title)
                DatePicker(title, selection: selection, displayedComponents: .hourAndMinute)
                    .labelsHidden()
            }
        } else {
            DatePicker(title, selection: selection, displayedComponents: .hourAndMinute)
        }
    }

    private var timeSection: some View {
        Section {
            timeRow("Starts at", selection: $startTime)
            if isTimed {
                timeRow("Ends at", selection: $endTime)
            }
        } header: {
            Text("Time")
        } footer: {
            if isTimed {
                if isDurationTooShort {
                    Text("Duration must be at least \(BlockSchedule.minimumDurationMinutes) minutes.")
                        .foregroundStyle(.red)
                } else {
                    Text("Duration: \(formattedComputedDuration)")
                }
            }
        }
    }

    private var formattedComputedDuration: String {
        DurationFormat.compact(minutes: computedDurationMinutes)
    }

    private var weekdaySection: some View {
        Section("Repeat") {
            WeekdayPickerView(selected: $selectedWeekdays)
        }
    }

    private var statusSection: some View {
        Section {
            Toggle("Enabled", isOn: $isEnabled)
        }
    }

    @ViewBuilder
    private var errorSection: some View {
        if let error {
            Section {
                MessageView(message: error.localizedDescription, color: .red)
            }
        }
    }

    private func presentPicker() {
        guard blockedMessage == nil else { return }
        screenTimeService.ifAuthorized {
            guard blockedMessage == nil else { return }
            isShowingAppSelect = true
        }
    }

    private var hasGlobalKey: Bool {
        Key.hasGlobalKey(in: keys)
    }

    private var blockedMessage: LocalizedStringKey? {
        BlockedMessage.managingSchedules(isBlocked: editState.isBlocked, hasGlobalKey: hasGlobalKey)
    }

    static func resolvedDurationMinutes(
        isTimed: Bool,
        computedDurationMinutes: Int,
        existing: BlockSchedule?
    ) -> Int {
        if isTimed {
            return computedDurationMinutes
        }
        return max(existing?.durationMinutes ?? BlockSchedule.minimumDurationMinutes, BlockSchedule.minimumDurationMinutes)
    }

    private func deleteSchedule() {
        guard let existing else { return }
        guard blockedMessage == nil else {
            screenTimeService.notifyUpdate()
            return
        }
        let remaining = allSchedules.filter { $0.id != existing.id }
        do {
            try scheduleService.remove(existing, remaining: remaining, screenTimeService: screenTimeService, hasEditAccess: { blockedMessage == nil })
            dismiss()
        } catch {
            self.error = error
        }
    }

    private func save() {
        guard blockedMessage == nil else {
            screenTimeService.notifyUpdate()
            return
        }
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        error = nil
        let components = Calendar.current.dateComponents([.hour, .minute], from: startTime)
        let durationMinutes = Self.resolvedDurationMinutes(
            isTimed: isTimed,
            computedDurationMinutes: computedDurationMinutes,
            existing: existing
        )

        let inserting = existing == nil && inserted == nil
        do {
            if let target = existing ?? inserted {
                let schedules = allSchedules.contains { $0.id == target.id } ? allSchedules : allSchedules + [target]
                try scheduleService.update(
                    target,
                    allSchedules: schedules,
                    screenTimeService: screenTimeService, hasEditAccess: { blockedMessage == nil },
                    edit: { schedule in
                        schedule.name = trimmed
                        schedule.selection = selection
                        schedule.startHour = components.hour ?? 0
                        schedule.startMinute = components.minute ?? 0
                        schedule.durationMinutes = durationMinutes
                        schedule.weekdays = selectedWeekdays
                        schedule.shouldBlock = shouldBlock
                        schedule.isTimed = isTimed
                        schedule.isEnabled = isEnabled
                        schedule.customDomains = storedCustomDomains
                    })
            } else {
                let nextIndex = SortIndexing.nextIndex(after: allSchedules, sortIndex: \.sortIndex)
                let schedule = BlockSchedule(
                    name: trimmed,
                    selection: selection,
                    startHour: components.hour ?? 0,
                    startMinute: components.minute ?? 0,
                    durationMinutes: durationMinutes,
                    weekdays: selectedWeekdays,
                    shouldBlock: shouldBlock,
                    isTimed: isTimed,
                    isEnabled: isEnabled,
                    sortIndex: nextIndex,
                    customDomains: storedCustomDomains
                )
                modelContext.insert(schedule)
                inserted = schedule
                try scheduleService.syncAndPersist(
                    schedule,
                    allSchedules: allSchedules + [schedule],
                    screenTimeService: screenTimeService, hasEditAccess: { blockedMessage == nil }
                )
            }
            dismiss()
        } catch let error as ScheduleRegistrationError where error != .tooManyActivities {
            if inserting, let inserted {
                modelContext.delete(inserted)
                self.inserted = nil
            }
            self.error = error
        } catch {
            self.error = error
        }
    }
}
