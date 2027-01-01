import SwiftData
import SwiftUI

struct SchedulesView: View {
    @EditAccess private var editState
    @Environment(ScreenTimeService.self) private var screenTimeService
    @Environment(\.navigationCoordinator) private var navigation

    @Query(sort: [SortDescriptor(\BlockSchedule.sortIndex)])
    private var schedules: [BlockSchedule]
    @Query private var selectedApps: [SelectedApps]
    @Query private var keys: [Key]
    @Query private var allSettings: [Settings]

    @State private var failedRepairs: [UUID: FailedSelectionRepair] = [:]
    @State private var isShowingSheet = false
    @State private var editingScheduleID: UUID?

    private var hasItemsToBlock: Bool {
        selectedApps.first?.hasItemsToBlock(customDomainsEnabled: allSettings.unwrapped.enableCustomDomains) == true
    }

    private var hasGlobalKey: Bool {
        Key.hasGlobalKey(in: keys)
    }

    private var blockedMessage: LocalizedStringKey? {
        BlockedMessage.managingSchedules(isBlocked: editState.isBlocked, hasGlobalKey: hasGlobalKey)
    }

    private var canAdd: Bool {
        hasItemsToBlock && blockedMessage == nil
    }

    var body: some View {
        NavigationStack {
            content
                .editProtectionBar(editState, unblockAllMessage: BlockedMessage.schedules) {
                    if let message = blockedMessage, !schedules.isEmpty {
                        FooterMessage(text: message)
                    }
                }
                .navigationTitle("Schedules")
                .settingsToolbar()
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        Button(action: openSheet) {
                            Label("Add Schedule", systemImage: "plus")
                        }
                        .disabled(!canAdd)
                        .sheet(isPresented: $isShowingSheet) {
                            ScheduleFormSheet()
                        }
                    }
                }
        }
    }

    @ViewBuilder
    private var content: some View {
        if schedules.isEmpty {
            emptyState
        } else {
            ReorderableListView(
                items: schedules,
                rowContent: { schedule in
                    ScheduleCardView(
                        schedule: schedule, editingScheduleID: $editingScheduleID, failedRepair: $failedRepairs[schedule.id])
                }, onMove: move
            )
            .editSheet(for: $editingScheduleID, in: schedules) { schedule in
                ScheduleFormSheet(existing: schedule)
            }
        }
    }

    private func move(from source: IndexSet, to destination: Int) {
        _ = SortIndexing.reorder(schedules, from: source, to: destination, sortIndex: \.sortIndex)
    }

    @ViewBuilder
    private var emptyState: some View {
        if !hasItemsToBlock {
            ContentUnavailableView(
                "Select Apps First",
                systemImage: "app.dashed",
                description: Text("Go to App Select to choose which apps to manage before creating schedules.")
            )
        } else if !hasGlobalKey {
            ContentUnavailableView {
                Label("No Keys", systemImage: "key.viewfinder")
            } description: {
                Text("Add a key in the Keys tab before creating schedules.")
            } actions: {
                Button("Go to Keys") { navigation.show(.keys) }
                    .buttonStyle(.borderedProminent)
            }
        } else if editState == .requiresUnblockAll {
            ContentUnavailableView(
                "Apps Blocked",
                systemImage: "lock.fill",
                description: Text("Unblock all apps to create schedules.")
            )
        } else {
            ContentUnavailableView(
                "No Schedules",
                systemImage: "calendar.badge.clock",
                description: Text("Create a schedule to automatically block or unblock apps at set times.")
            )
        }
    }

    private func openSheet() {
        guard canAdd else {
            screenTimeService.notifyUpdate()
            return
        }
        screenTimeService.ifAuthorized {
            guard canAdd else {
                screenTimeService.notifyUpdate()
                return
            }
            isShowingSheet = true
        }
    }
}
