import SwiftData
import SwiftUI

@propertyWrapper
struct EditAccess: DynamicProperty {
    @Environment(\.modelContext) private var modelContext
    @Environment(ScreenTimeService.self) private var screenTimeService
    @Environment(EditSessionService.self) private var editSessionService
    @Environment(TimedUnblockService.self) private var timedUnblockService
    @Environment(DraftKeys.self) private var draft: DraftKeys?
    @Query private var allSettings: [Settings]
    @Query private var keys: [Key]

    private let purpose: EditAccessPurpose

    init(purpose: EditAccessPurpose = .standard) {
        self.purpose = purpose
    }

    var wrappedValue: EditProtectionState {
        if screenTimeService.isCheckingBlocks, purpose != .addingGlobalKey || Key.hasUsableGlobalKey(in: keys) { return .checkingBlocks }
        return editSessionService.access(
            mode: allSettings.unwrapped.editProtectionMode,
            keys: keys,
            activeShieldCount: screenTimeService.activeShieldCount(),
            purpose: purpose
        )
    }

    var projectedValue: ModelEdits {
        ModelEdits(
            context: modelContext, draft: draft, screenTime: screenTimeService, timers: timedUnblockService,
            hasEditAccess: { !wrappedValue.isBlocked }
        )
    }
}

struct RequestEditUnblockAction {
    private let handler: () -> Void

    init(_ handler: @escaping () -> Void = {}) {
        self.handler = handler
    }

    func callAsFunction() {
        handler()
    }
}

extension EnvironmentValues {
    @Entry var requestEditUnblock = RequestEditUnblockAction()
}

struct EditUnblockHostModifier: ViewModifier {
    @Environment(ScreenTimeService.self) private var screenTimeService
    @Environment(EditSessionService.self) private var editSessionService
    @Query private var allSettings: [Settings]

    @State private var authAction: ProtectedAction?
    @State private var durationGrant: EditUnblockGrant?
    @State private var pendingDurationGrant: EditUnblockGrant?
    @State private var isKeySheetPresented = false

    private var settings: Settings {
        allSettings.unwrapped
    }

    func body(content: Content) -> some View {
        content
            .environment(\.requestEditUnblock, RequestEditUnblockAction(requestUnblock))
            .background {
                Color.clear
                    .keySelect(
                        action: $authAction,
                        defaultKeyType: settings.resolvedEditDefaultKeyType,
                        isKeySheetPresented: $isKeySheetPresented
                    )
            }
            .background {
                Color.clear
                    .sheet(item: $durationGrant) { grant in
                        EditUnblockDurationSheet(grant: grant)
                    }
            }
            .onChange(of: screenTimeService.blockCheckID) {
                pendingDurationGrant = nil
                durationGrant = nil
                authAction = nil
            }
            .onChange(of: isKeySheetPresented) { _, presented in
                guard !presented, let grant = pendingDurationGrant else { return }
                pendingDurationGrant = nil
                durationGrant = grant
            }
    }

    private func requestUnblock() {
        guard let checkID = screenTimeService.blockCheckID, authAction == nil, !isKeySheetPresented, pendingDurationGrant == nil, durationGrant == nil
        else { return }
        authAction = .weaken { proof in
            guard screenTimeService.blockCheckID == checkID else { return }
            completeUnblock(proof, checkID: checkID)
        }
    }

    private func completeUnblock(_ proof: KeyProof, checkID: UUID) {
        guard let grant = EditUnblockGrant(proof: proof, checkID: checkID) else { return }
        if let duration = settings.resolvedEditDefaultDuration {
            BlockActions.unblockEditing(for: .timed(duration), grant: grant, editSessionService: editSessionService)
        } else if isKeySheetPresented {
            pendingDurationGrant = grant
        } else {
            durationGrant = grant
        }
    }
}

struct ActiveEditSessionBarModifier: ViewModifier {
    @Environment(EditSessionService.self) private var editSessionService
    @Query private var allSettings: [Settings]
    @Query private var keys: [Key]

    func body(content: Content) -> some View {
        content
            .bottomFooter {
                if case .sessionActive(let endDate) = editSessionService.access(
                    mode: allSettings.unwrapped.editProtectionMode,
                    keys: keys,
                    activeShieldCount: 0
                ) {
                    ActiveEditSessionBarContent(endDate: endDate)
                }
            }
    }
}

private struct BlockedKeyBarContent: View {
    @Environment(\.requestEditUnblock) private var requestEditUnblock

    var body: some View {
        AdaptiveStack(spacing: DS.Spacing.md) {
            Label("Editing is blocked.", systemImage: "lock.fill")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("editProtection.blockedLabel")

            Button("Unblock Editing") { requestEditUnblock() }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("editProtection.unblockButton")
        }
        .padding(.horizontal, DS.Spacing.lg)
        .padding(.vertical, DS.Spacing.md)
    }
}

private struct ActiveEditSessionBarContent: View {
    @Environment(EditSessionService.self) private var editSessionService
    let endDate: Date?

    var body: some View {
        AdaptiveStack(spacing: DS.Spacing.md) {
            HStack(spacing: DS.Spacing.sm) {
                Image(systemName: endDate == nil ? "lock.open.fill" : "timer")
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: DS.Spacing.xs) {
                    Text("Edit Session Active")
                        .font(.footnote.weight(.semibold))
                    if let endDate {
                        Text(timerInterval: .now...max(.now, endDate), countsDown: true)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Until Manually Re-Blocked")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("editProtection.activeLabel")

            Button("Block Editing", action: blockEditing)
                .buttonStyle(.bordered)
                .tint(.orange)
                .accessibilityIdentifier("editProtection.blockButton")
        }
        .padding(.horizontal, DS.Spacing.lg)
        .padding(.vertical, DS.Spacing.md)
    }

    private func blockEditing() {
        BlockActions.blockEditing(editSessionService: editSessionService)
    }
}

extension View {
    func editUnblockHost() -> some View {
        modifier(EditUnblockHostModifier())
    }

    func editProtectionBar<Fallback: View>(
        _ state: EditProtectionState,
        unblockAllMessage: LocalizedStringKey,
        @ViewBuilder fallback: () -> Fallback = { EmptyView() }
    ) -> some View {
        bottomFooter {
            switch state {
            case .sessionActive(let endDate):
                ActiveEditSessionBarContent(endDate: endDate)
            case .checkingBlocks:
                FooterMessage(text: BlockedMessage.checking)
            case .requiresKey:
                BlockedKeyBarContent()
            case .requiresUnblockAll:
                FooterMessage(text: unblockAllMessage)
            case .open:
                fallback()
            }
        }
    }

    func activeEditSessionBar() -> some View {
        modifier(ActiveEditSessionBarModifier())
    }
}
