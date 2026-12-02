import SwiftData
import SwiftUI

struct GroupsView: View {
    @Environment(ScreenTimeService.self) private var screenTimeService
    @Query(sort: [SortDescriptor(\AppGroup.sortIndex)])
    private var appGroups: [AppGroup]
    @Query private var selectedApps: [SelectedApps]
    @Query private var allSettings: [Settings]
    @State private var isShowingSheet = false

    @State private var authAction: ProtectedAction?
    @State private var pendingGroupID: UUID?
    @State private var durationGrant: UnblockGrant?
    @State private var unblockAlert: UnblockAlert?

    private var hasSelection: Bool {
        selectedApps.first?.hasItemsToBlock(customDomainsEnabled: allSettings.unwrapped.enableCustomDomains) == true
    }

    private var isBlocked: Bool {
        screenTimeService.activeShieldCount() > 0
    }

    var body: some View {
        NavigationStack {
            content
                .bottomFooter {
                    if isBlocked, hasSelection || !appGroups.isEmpty {
                        FooterMessage(text: BlockedMessage.groups)
                    }
                }
                .navigationTitle("App Groups")
                .settingsToolbar()
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        Button(action: openSheet) {
                            Label("Add Group", systemImage: "plus")
                        }
                        .disabled(!hasSelection || isBlocked)
                        .sheet(isPresented: $isShowingSheet) {
                            GroupFormSheet()
                        }
                    }
                }
        }
    }

    @ViewBuilder
    private var content: some View {
        if appGroups.isEmpty {
            emptyState
        } else {
            ReorderableListView(
                items: appGroups,
                rowContent: { group in
                    GroupListCardView(
                        appGroup: group,
                        authAction: $authAction,
                        pendingGroupID: $pendingGroupID,
                        durationGrant: $durationGrant,
                        unblockAlert: $unblockAlert
                    )
                },
                onMove: isBlocked ? nil : { move(from: $0, to: $1) }
            )
            // Host the key prompt on the stable list, scoped to whichever card
            // triggered it, instead of on the card row.
            .protectedAction(
                $authAction,
                defaultKeyType: allSettings.unwrapped.defaultKeyType(
                    for: appGroups.first { $0.id == pendingGroupID }
                ),
                keyGroupID: pendingGroupID
            )
            .sheet(item: $durationGrant) { grant in
                UnblockDurationSheet(grant: grant) { unblockAlert = UnblockAlert($0) }
            }
            .unblockAlert($unblockAlert)
        }
    }

    private func move(from source: IndexSet, to destination: Int) {
        guard !isBlocked else { return }
        _ = SortIndexing.reorder(appGroups, from: source, to: destination, sortIndex: \.sortIndex)
    }

    @ViewBuilder
    private var emptyState: some View {
        if hasSelection {
            ContentUnavailableView {
                Label("No Groups", systemImage: AppIcons.groups)
            } description: {
                Text("Groups give you more granular control over which apps to block and unblock.")
            } actions: {
                Button("Create Group", action: openSheet)
                    .buttonStyle(.borderedProminent)
                    .disabled(isBlocked)
            }
        } else {
            ContentUnavailableView {
                Label("No App Selection", systemImage: "app.dashed")
            } description: {
                Text("Choose your apps in the App Select tab first. Then you can create groups for more granular control.")
            }
        }
    }

    private func openSheet() {
        guard !isBlocked else { return }
        screenTimeService.ifAuthorized {
            guard !isBlocked else { return }
            isShowingSheet = true
        }
    }
}
