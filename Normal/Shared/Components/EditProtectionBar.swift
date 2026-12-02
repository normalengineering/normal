import SwiftData
import SwiftUI
import UIKit

@propertyWrapper
struct EditAccess: DynamicProperty {
    @Environment(ScreenTimeService.self) private var screenTimeService
    @Environment(EditSessionService.self) private var editSessionService
    @Query private var allSettings: [Settings]
    @Query private var keys: [Key]

    private let allowWhenNoKeys: Bool

    init(allowWhenNoKeys: Bool = false) {
        self.allowWhenNoKeys = allowWhenNoKeys
    }

    var wrappedValue: EditProtectionState {
        editSessionService.access(
            mode: allSettings.unwrapped.editProtectionMode,
            keys: keys,
            activeShieldCount: screenTimeService.activeShieldCount(),
            allowWhenNoKeys: allowWhenNoKeys
        )
    }
}

extension EnvironmentValues {
    @Entry var requestEditUnblock: () -> Void = {}
}

struct EditUnblockHostModifier: ViewModifier {
    @Environment(EditSessionService.self) private var editSessionService
    @Query private var allSettings: [Settings]

    @State private var authAction: ProtectedAction?
    @State private var durationGrant: EditUnlockGrant?
    @State private var pendingDurationGrant: EditUnlockGrant?
    @State private var isKeySheetPresented = false

    private var settings: Settings {
        allSettings.unwrapped
    }

    func body(content: Content) -> some View {
        content
            .environment(\.requestEditUnblock, requestUnblock)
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
                        EditUnlockDurationSheet(grant: grant)
                    }
            }
            .onChange(of: isKeySheetPresented) { _, presented in
                guard !presented, let grant = pendingDurationGrant else { return }
                pendingDurationGrant = nil
                durationGrant = grant
            }
    }

    private func requestUnblock() {
        guard authAction == nil, !isKeySheetPresented, pendingDurationGrant == nil, durationGrant == nil else { return }
        authAction = .weaken { proof in
            completeUnblock(proof)
        }
    }

    private func completeUnblock(_ proof: KeyProof) {
        guard let grant = EditUnlockGrant(proof: proof) else { return }
        if let duration = settings.resolvedEditDefaultDuration {
            editSessionService.unblock(for: .timed(duration), grant: grant)
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        } else if isKeySheetPresented {
            pendingDurationGrant = grant
        } else {
            durationGrant = grant
        }
    }
}

struct EditProtectionBarModifier<Fallback: View>: ViewModifier {
    @Environment(\.requestEditUnblock) private var requestEditUnblock
    @EditAccess private var editState

    let unblockAllMessage: LocalizedStringKey
    let blockedLabel: LocalizedStringKey
    let fallback: Fallback

    init(
        unblockAllMessage: LocalizedStringKey,
        blockedLabel: LocalizedStringKey,
        allowWhenNoKeys: Bool,
        fallback: Fallback
    ) {
        self.unblockAllMessage = unblockAllMessage
        self.blockedLabel = blockedLabel
        self.fallback = fallback
        _editState = EditAccess(allowWhenNoKeys: allowWhenNoKeys)
    }

    func body(content: Content) -> some View {
        content
            .bottomFooter {
                switch editState {
                case .sessionActive(let endDate):
                    ActiveEditSessionBarContent(endDate: endDate)
                case .requiresKey:
                    BlockedKeyBarContent(label: blockedLabel, onUnblock: requestEditUnblock)
                case .requiresUnblockAll:
                    FooterMessage(text: unblockAllMessage)
                case .open:
                    fallback
                }
            }
    }
}

struct ActiveEditSessionBarModifier: ViewModifier {
    @Environment(EditSessionService.self) private var editSessionService
    @Query private var allSettings: [Settings]
    @Query private var keys: [Key]

    private var activeSessionEndDate: Date?? {
        guard
            case .sessionActive(let endDate) = editSessionService.access(
                mode: allSettings.unwrapped.editProtectionMode,
                keys: keys,
                activeShieldCount: 0
            )
        else { return nil }
        return endDate
    }

    func body(content: Content) -> some View {
        content
            .bottomFooter {
                if let endDate = activeSessionEndDate {
                    ActiveEditSessionBarContent(endDate: endDate)
                }
            }
    }
}

private struct BlockedKeyBarContent: View {
    let label: LocalizedStringKey
    let onUnblock: () -> Void

    var body: some View {
        AdaptiveStack(spacing: DS.Spacing.md) {
            Label(label, systemImage: "lock.fill")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("editProtection.blockedLabel")

            Button("Unblock Editing", action: onUnblock)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .accessibilityIdentifier("editProtection.unblockButton")
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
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
                VStack(alignment: .leading, spacing: DS.Spacing.xs - 2) {
                    Text("Editing Unblocked")
                        .font(.footnote.weight(.semibold))
                    if let endDate {
                        Text(timerInterval: .now...max(.now, endDate), countsDown: true)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Until manually re-blocked")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("editProtection.activeLabel")

            Button("Block Now", action: blockEditing)
                .buttonStyle(.bordered)
                .tint(.orange)
                .controlSize(.small)
                .accessibilityIdentifier("editProtection.blockButton")
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .padding(.horizontal, DS.Spacing.lg)
        .padding(.vertical, DS.Spacing.md)
    }

    private func blockEditing() {
        editSessionService.block()
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }
}

extension View {
    func editUnblockHost() -> some View {
        modifier(EditUnblockHostModifier())
    }

    func editProtectionBar(
        unblockAllMessage: LocalizedStringKey,
        blockedLabel: LocalizedStringKey = "Editing is blocked.",
        allowWhenNoKeys: Bool = false
    ) -> some View {
        modifier(
            EditProtectionBarModifier(
                unblockAllMessage: unblockAllMessage,
                blockedLabel: blockedLabel,
                allowWhenNoKeys: allowWhenNoKeys,
                fallback: EmptyView()
            ))
    }

    func editProtectionBar<Fallback: View>(
        unblockAllMessage: LocalizedStringKey,
        blockedLabel: LocalizedStringKey = "Editing is blocked.",
        allowWhenNoKeys: Bool = false,
        @ViewBuilder fallback: () -> Fallback
    ) -> some View {
        modifier(
            EditProtectionBarModifier(
                unblockAllMessage: unblockAllMessage,
                blockedLabel: blockedLabel,
                allowWhenNoKeys: allowWhenNoKeys,
                fallback: fallback()
            ))
    }

    func activeEditSessionBar() -> some View {
        modifier(ActiveEditSessionBarModifier())
    }
}
