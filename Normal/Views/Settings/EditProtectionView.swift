import SwiftData
import SwiftUI

struct EditProtectionView: View {
    @Environment(ScreenTimeService.self) private var screenTimeService
    @Environment(TimedUnblockService.self) private var timedUnblockService
    @Environment(EditSessionService.self) private var editSessionService
    @Query private var keys: [Key]

    let settings: Settings

    @State private var authAction: ProtectedAction?
    @State private var saveFailed = false

    private var globalKeyTypes: [KeyType] {
        KeyType.selectable(registered: Key.scoped(keys, toGroup: nil).map(\.type))
    }

    var body: some View {
        Form {
            modeSection

            if settings.editProtectionMode == .requireKey {
                UnblockingDefaultsSection(
                    durationOverride: Bindable(settings).editDurationOverride,
                    keyOverride: Bindable(settings).editKeyOverride,
                    durations: settings.unblockDurations,
                    availableKeyTypes: globalKeyTypes,
                    appDefaultDuration: settings.defaultDuration,
                    appDefaultKeyType: settings.defaultKeyType,
                    durationAccessibilityID: "editProtection.defaultDuration",
                    keyAccessibilityID: "editProtection.defaultKey",
                    footer: "Choose a default key or duration when unblocking editing, or inherit your app defaults."
                )
            }
        }
        .animation(.default, value: settings.editProtectionMode)
        .navigationTitle("Edit Protection")
        .onAppear {
            guard !screenTimeService.isCheckingBlocks else { return }
            timedUnblockService.reconcile(screenTimeService: screenTimeService)
        }
        .onChange(of: screenTimeService.blockCheckID) { authAction = nil }
        .navigationBarTitleDisplayMode(.inline)
        .keySelect(
            action: $authAction,
            defaultKeyType: settings.resolvedEditDefaultKeyType
        )
    }

    private var isUnblockAllDisabled: Bool {
        if screenTimeService.isCheckingBlocks { return true }
        return editSessionService.modeChangeAccess(
            from: settings.editProtectionMode,
            to: .unblockAll,
            keys: keys,
            activeShieldCount: screenTimeService.activeShieldCount()
        ) == .requiresUnblockAll
    }

    private var modeSection: some View {
        Section {
            ForEach(EditProtectionMode.allCases) { mode in
                modeRow(mode)
            }
        } header: {
            Text("Allow Editing")
        } footer: {
            if saveFailed {
                MessageView(text: Text("Couldn't Save"), color: .red)
            }
            if screenTimeService.isCheckingBlocks {
                Text(BlockedMessage.checking)
            } else if isUnblockAllDisabled {
                Text("Unblock all apps to change this setting.")
            } else if globalKeyTypes.isEmpty {
                Text("Add a global key that works on this device to use With a Key.")
            } else {
                Text(settings.editProtectionMode.footer)
            }
        }
    }

    private func modeRow(_ mode: EditProtectionMode) -> some View {
        let isSelected = settings.editProtectionMode == mode
        let isDisabled = mode == .unblockAll ? isUnblockAllDisabled : globalKeyTypes.isEmpty
        return ChoiceListRow(
            title: LocalizedStringKey(mode.label),
            subtitle: LocalizedStringKey(mode.description),
            isSelected: isSelected
        ) {
            saveFailed = false
            authAction = editSessionService.requestModeChange(
                to: mode, settings: settings, keys: keys, screenTime: screenTimeService, timers: timedUnblockService
            ) {
                saveFailed = true
            }
        }
        .opacity(isDisabled ? DS.Opacity.dim : 1)
        .disabled(isDisabled)
        .accessibilityIdentifier("settings.editProtection.\(mode.rawValue)")
    }
}
