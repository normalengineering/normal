import FamilyControls
import SwiftData
import SwiftUI

struct GroupListCardView: View {
    @Environment(ScreenTimeService.self) private var screenTimeService
    @Environment(TimedUnblockService.self) private var timedUnblockService
    @Environment(\.modelContext) private var modelContext

    @Query private var selectedApps: [SelectedApps]
    @Query private var allSettings: [Settings]
    @Query private var allKeys: [Key]

    let appGroup: AppGroup
    // Hosted on the stable GroupsView list rather than this card: a sheet attached to
    // a card row whose block/unblock buttons swap gets wedged and won't re-present.
    @Binding var authAction: ProtectedAction?
    @Binding var pendingGroupID: UUID?
    @Binding var durationGrant: UnblockGrant?
    @Binding var unblockAlert: UnblockAlert?

    @State private var isEditing = false
    @State private var isReselecting = false
    @State private var showDeleteConfirmation = false

    private var settings: Settings {
        allSettings.unwrapped
    }

    private var customDomains: [String] {
        settings.enableCustomDomains ? appGroup.customDomains : []
    }

    private var isBlocked: Bool {
        screenTimeService.activeShieldCount() > 0
    }

    private var hasGlobalKey: Bool {
        Key.hasGlobalKey(in: allKeys)
    }

    private var reselectionBlockedMessage: LocalizedStringKey? {
        if isBlocked {
            BlockedMessage.groups
        } else if !hasGlobalKey {
            "Add a key in the Keys tab to manage groups."
        } else {
            nil
        }
    }

    private var blockStatus: BlockStatus {
        screenTimeService.blockStatus(selection: appGroup.selection, customDomains: customDomains)
    }

    private var isTimedUnblockActive: Bool {
        timedUnblockService.isGroupUnblockActive(groupId: appGroup.id)
    }

    private var unblockEndDate: Date? {
        timedUnblockService.groupUnblockEndDate(groupId: appGroup.id)
    }

    private var showsTimedUnblock: Bool {
        blockStatus.showsGroupTimedUnblock(timedUnblockActive: isTimedUnblockActive)
    }

    private var needsSync: Bool {
        guard let main = selectedApps.first else { return false }
        if !appGroup.selection.isSubset(of: main.selection) {
            return true
        }
        if settings.enableCustomDomains,
            CustomDomains.needsResync(appGroup.customDomains, main: main.customDomains)
        {
            return true
        }
        return false
    }

    var body: some View {
        GlassCard {
            header
            tokenStrip
            if needsSync {
                syncWarningText
            }
            if !needsSync, showsTimedUnblock, let endDate = unblockEndDate, endDate > .now {
                timedUnblockRow(endDate: endDate)
            }
            if !needsSync && !showsTimedUnblock {
                actionRow
            }
        }
        .opacity(needsSync ? DS.Opacity.dim : 1)
        .onTapGesture {
            if needsSync, !isBlocked, hasGlobalKey {
                isReselecting = true
            } else {
                isEditing = true
            }
        }
        .editDeleteContextMenu(
            isDisabled: isBlocked || !hasGlobalKey,
            onEdit: {
                if needsSync, !isBlocked, hasGlobalKey {
                    isReselecting = true
                } else {
                    isEditing = true
                }
            },
            onDelete: { showDeleteConfirmation = true }
        )
        .sheet(isPresented: $isEditing) {
            GroupFormSheet(existing: appGroup)
        }
        .sheet(isPresented: $isReselecting) {
            SelectAppsForGroupSheet(
                selection: .constant(appGroup.selection),
                customDomains: .constant(appGroup.customDomains),
                saveBlockedMessage: reselectionBlockedMessage
            ) { newSelection, newDomains in
                guard !isBlocked, hasGlobalKey else { return false }
                appGroup.selection = newSelection
                appGroup.customDomains = newDomains
                appGroup.lastUpdated = .now
                timedUnblockService.updateGroupSelection(
                    groupId: appGroup.id,
                    selection: newSelection,
                    customDomains: settings.enableCustomDomains ? newDomains : [],
                    screenTimeService: screenTimeService
                )
                return true
            }
        }
        .deleteConfirmation(
            title: "Delete Group?",
            itemName: appGroup.name,
            isPresented: $showDeleteConfirmation,
            onDelete: {
                guard !isBlocked, hasGlobalKey else { return }
                BlockActions.deleteGroup(
                    appGroup,
                    keys: allKeys,
                    from: modelContext,
                    timedUnblockService: timedUnblockService,
                    screenTimeService: screenTimeService
                )
            }
        )
    }

    private func requestAction(_ action: ProtectedAction) {
        pendingGroupID = appGroup.id
        authAction = action
    }

    private func blockGroup() {
        BlockActions.blockGroup(
            appGroup,
            settings: settings,
            screenTimeService: screenTimeService,
            timedUnblockService: timedUnblockService
        )
    }

    private var header: some View {
        AdaptiveStack(spacing: DS.Spacing.sm) {
            Text(appGroup.name)
                .font(.headline)
                .frame(maxWidth: .infinity, alignment: .leading)
            statusBadge
        }
    }

    @ViewBuilder
    private var statusBadge: some View {
        if needsSync {
            StatusBadge(title: "Needs Update", systemImage: "exclamationmark.triangle.fill", tint: .yellow)
        } else if showsTimedUnblock {
            StatusBadge(title: "Timed Unblock", systemImage: "timer", tint: .orange)
        } else {
            StatusBadge(title: LocalizedStringKey(blockStatus.shortLabel), systemImage: blockStatus.icon, tint: blockStatus.color)
        }
    }

    private var tokenStrip: some View {
        SelectionIconRow(
            tokens: appGroup.selection.allTokens,
            customDomains: customDomains,
            maxCount: 6
        )
    }

    private var syncWarningText: some View {
        Text("Your selection changed. Please re-select apps or domains in this group.")
            .font(.subheadline)
            .foregroundStyle(.secondary)
    }

    private func timedUnblockRow(endDate: Date) -> some View {
        AdaptiveStack(spacing: DS.Spacing.sm) {
            HStack(spacing: DS.Spacing.sm) {
                Image(systemName: "timer").foregroundStyle(.orange)
                Text(timerInterval: .now...endDate, countsDown: true)
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                requestAction(.tighten(blockGroup))
            } label: {
                Text("Block Now").font(.caption.weight(.semibold))
            }
            .buttonStyle(.bordered)
            .tint(.orange)
        }
    }

    private var actionRow: some View {
        AdaptiveStack(spacing: DS.Spacing.md - 2) {
            if blockStatus != .all {
                blockButton
            }
            if blockStatus != .none {
                unblockButton
            }
        }
    }

    private var blockButton: some View {
        CardActionButton(
            title: blockStatus == .some ? "Block All" : "Block",
            systemImage: "lock.fill",
            prominent: true,
            tint: .blue
        ) {
            requestAction(.tighten(blockGroup))
        }
        .accessibilityIdentifier("group.blockButton")
    }

    private var unblockButton: some View {
        CardActionButton(
            title: blockStatus == .some ? "Unblock All" : "Unblock",
            systemImage: "lock.open.fill",
            prominent: false
        ) {
            requestAction(.weaken(unblockGroup))
        }
        .accessibilityIdentifier("group.unblockButton")
    }

    private func unblockGroup(_ proof: KeyProof) {
        guard let grant = UnblockGrant(.group(appGroup), proof: proof) else { return }
        guard let duration = settings.defaultDuration(for: appGroup) else {
            durationGrant = grant
            return
        }
        do {
            let timing = try BlockActions.unblock(
                grant,
                for: .timed(duration),
                settings: settings,
                screenTimeService: screenTimeService,
                timedUnblockService: timedUnblockService
            )
            unblockAlert = UnblockAlert(timing)
        } catch {
            unblockAlert = .failed(error)
        }
    }
}
