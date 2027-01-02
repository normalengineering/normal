import FamilyControls
import SwiftData
import SwiftUI

struct GroupListCardView: View {
    @EditAccess private var editState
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
    @Binding var failedRepair: FailedSelectionRepair?

    @State private var isEditing = false
    @State private var repair: SelectionDraft?
    @State private var showDeleteConfirmation = false

    private var settings: Settings {
        allSettings.unwrapped
    }

    private var customDomains: [String] {
        settings.enableCustomDomains ? appGroup.customDomains : []
    }

    private var hasGlobalKey: Bool {
        Key.hasGlobalKey(in: allKeys)
    }

    private var canManage: Bool {
        !editState.isBlocked && hasGlobalKey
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

    private var mainSelection: SelectionConstraint {
        SelectionConstraint(main: selectedApps.first, customDomainsEnabled: settings.enableCustomDomains)
    }

    private var blockingError: BlockIntentError? { mainSelection.blockingError(for: appGroup) }

    private var needsSync: Bool { blockingError == .groupNeedsUpdate }

    private var hasRetry: Bool {
        failedRepair?.matches(appGroup.selection, domains: appGroup.customDomains, websitesEnabled: settings.enableCustomDomains) == true
    }

    var body: some View {
        GlassCard {
            header
            tokenStrip
            if let blockingError {
                Text(blockingError.localizedStringResource)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else if showsTimedUnblock, let endDate = unblockEndDate, endDate > .now {
                timedUnblockRow(endDate: endDate)
            } else {
                actionRow
            }
            if hasRetry {
                InterruptedSelectionMessage(editState: editState, hasGlobalKey: hasGlobalKey, hasSelection: !mainSelection.isEmpty)
            }
        }
        .opacity(needsSync ? DS.Opacity.dim : 1)
        .onTapGesture(perform: openCard)
        .editDeleteContextMenu(
            isDisabled: !canManage,
            onEdit: openCard,
            onDelete: { showDeleteConfirmation = true }
        )
        .sheet(isPresented: $isEditing) {
            GroupFormSheet(existing: appGroup)
        }
        .sheet(item: $repair) { request in
            SelectAppsForGroupSheet(
                selection: .constant(appGroup.selection),
                customDomains: .constant(appGroup.customDomains),
                repair: request,
                failedRepair: $failedRepair,
                saveBlockedMessage: BlockedMessage.managingGroups(isBlocked: editState.isBlocked, hasGlobalKey: hasGlobalKey),
                onSave: commitReselection
            )
        }
        .deleteConfirmation(
            title: "Delete Group?",
            itemName: appGroup.name,
            isPresented: $showDeleteConfirmation,
            onDelete: {
                guard canManage else {
                    screenTimeService.notifyUpdate()
                    return
                }
                if !BlockActions.deleteGroup(
                    appGroup,
                    from: modelContext,
                    timedUnblockService: timedUnblockService,
                    screenTimeService: screenTimeService,
                    hasEditAccess: { canManage }
                ) {
                    unblockAlert = .deleteFailed
                }
            }
        )
    }

    private func openCard() {
        guard repair == nil else { return }
        if needsSync || hasRetry, canManage {
            repair = SelectionDraft(retry: failedRepair)
            failedRepair = nil
        } else {
            isEditing = true
        }
    }

    private func requestAction(_ action: ProtectedAction) {
        pendingGroupID = appGroup.id
        authAction = action
    }

    private func blockGroup() {
        do {
            try BlockActions.blockGroup(
                appGroup,
                in: mainSelection,
                screenTimeService: screenTimeService,
                timedUnblockService: timedUnblockService
            )
        } catch {
            unblockAlert = .blockFailed
        }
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

    private func commitReselection(_ newSelection: FamilyActivitySelection, _ newDomains: [String]) -> SelectionSaveResult {
        guard canManage else {
            screenTimeService.notifyUpdate()
            return .failed()
        }
        guard newSelection != appGroup.selection || newDomains != appGroup.customDomains else { return .saved }
        let items = SelectionConstraint(
            selection: newSelection, customDomains: newDomains, customDomainsEnabled: settings.enableCustomDomains
        )
        guard
            BlockActions.saveGroupSelection(
                items,
                for: appGroup,
                timedUnblockService: timedUnblockService,
                screenTimeService: screenTimeService,
                hasEditAccess: { canManage }
            )
        else { return .failed() }
        return .saved
    }

    private func timedUnblockRow(endDate: Date) -> some View {
        AdaptiveStack(spacing: DS.Spacing.sm) {
            HStack(spacing: DS.Spacing.sm) {
                Image(systemName: "timer")
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)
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
