import SwiftData
import SwiftUI

struct GroupsView: View {
    @EditAccess private var editState
    @Environment(ScreenTimeService.self) private var screenTimeService
    @Environment(\.navigationCoordinator) private var navigation
    @Environment(\.modelContext) private var modelContext
    @Query(sort: [SortDescriptor(\AppGroup.sortIndex)])
    private var appGroups: [AppGroup]
    @Query private var selectedApps: [SelectedApps]
    @Query private var keys: [Key]
    @Query private var allSettings: [Settings]
    @State private var failedRepairs: [UUID: FailedSelectionRepair] = [:]
    @State private var isShowingSheet = false
    @State private var editingGroupID: UUID?

    @State private var authAction: ProtectedAction?
    @State private var pendingGroupID: UUID?
    @State private var durationGrant: UnblockGrant?
    @State private var unblockAlert: UnblockAlert?

    private var hasSelection: Bool {
        selectedApps.first?.hasItemsToBlock(customDomainsEnabled: allSettings.unwrapped.enableCustomDomains) == true
    }

    private var hasGlobalKey: Bool {
        Key.hasGlobalKey(in: keys)
    }

    private var canManage: Bool {
        !editState.isBlocked && hasGlobalKey
    }

    private var canAdd: Bool {
        hasSelection && canManage
    }

    private var bottomMessage: LocalizedStringKey? {
        BlockedMessage.managingGroups(isBlocked: editState.isBlocked, hasGlobalKey: hasGlobalKey)
    }

    var body: some View {
        NavigationStack {
            content
                .editProtectionBar(editState, unblockAllMessage: BlockedMessage.groups) {
                    if let message = bottomMessage, !appGroups.isEmpty {
                        FooterMessage(text: message)
                    }
                }
                .navigationTitle("App Groups")
                .settingsToolbar()
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        Button(action: openSheet) {
                            Label("Add Group", systemImage: "plus")
                        }
                        .disabled(!canAdd)
                        .sheet(isPresented: $isShowingSheet) {
                            NewGroupSheet(container: modelContext.container)
                        }
                    }
                }
        }
    }

    @ViewBuilder
    private var content: some View {
        if appGroups.isEmpty {
            emptyState
                .unblockAlert($unblockAlert)
        } else {
            ReorderableListView(
                items: appGroups,
                rowContent: { group in
                    GroupListCardView(
                        appGroup: group,
                        authAction: $authAction,
                        pendingGroupID: $pendingGroupID,
                        durationGrant: $durationGrant,
                        unblockAlert: $unblockAlert,
                        editingGroupID: $editingGroupID,
                        failedRepair: $failedRepairs[group.id]
                    )
                }, onMove: move
            )
            // Host the key prompt on the stable list, scoped to whichever card
            // triggered it, instead of on the card row.
            .protectedAction(
                $authAction,
                alert: $unblockAlert,
                defaultKeyType: allSettings.unwrapped.defaultKeyType(
                    for: appGroups.first { $0.id == pendingGroupID }
                ),
                keyGroupID: pendingGroupID
            )
            .sheet(item: $durationGrant) { grant in
                UnblockDurationSheet(grant: grant) { unblockAlert = UnblockAlert($0) }
            }
            .editSheet(for: $editingGroupID, in: appGroups) { group in
                GroupFormSheet(existing: group)
            }
        }
    }

    private func move(from source: IndexSet, to destination: Int) {
        _ = SortIndexing.reorder(appGroups, from: source, to: destination, sortIndex: \.sortIndex)
    }

    @ViewBuilder
    private var emptyState: some View {
        if !hasSelection {
            ContentUnavailableView {
                Label("No App Selection", systemImage: "app.dashed")
            } description: {
                Text("Choose your apps in the App Select tab first. Then you can create groups for more granular control.")
            }
        } else if !hasGlobalKey {
            ContentUnavailableView {
                Label("No Keys", systemImage: "key.viewfinder")
            } description: {
                Text("Add a key in the Keys tab before creating groups.")
            } actions: {
                Button("Go to Keys") { navigation.show(.keys) }
                    .buttonStyle(.borderedProminent)
            }
        } else if editState == .requiresUnblockAll {
            ContentUnavailableView(
                "Apps Blocked",
                systemImage: "lock.fill",
                description: Text("Unblock all apps to create groups.")
            )
        } else {
            ContentUnavailableView {
                Label("No Groups", systemImage: AppIcons.groups)
            } description: {
                Text("Groups give you more granular control over which apps to block and unblock.")
            } actions: {
                Button("Create Group", action: openSheet)
                    .disabled(!canAdd)
                    .buttonStyle(.borderedProminent)
            }
        }
    }

    private func openSheet() {
        screenTimeService.ifAuthorized {
            guard canManage else { return }
            do {
                try modelContext.save()
                isShowingSheet = true
            } catch {
                unblockAlert = .updateFailed
            }
        }
    }
}

private struct NewGroupSheet: View {
    @State private var draft: ModelContext

    init(container: ModelContainer) {
        _draft = State(initialValue: ModelContext(container, isAutosaveEnabled: false))
    }

    var body: some View {
        GroupFormSheet()
            .modelContext(draft)
    }
}
