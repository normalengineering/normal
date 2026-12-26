import SwiftUI

struct KeyProtectedToggle: View {
    let title: LocalizedStringKey
    let isOn: Bool
    var defaultKeyType: KeyType?
    let onEnable: @MainActor () -> Bool
    let onDisable: @MainActor (KeyProof) -> Bool

    @State private var authAction: ProtectedAction?
    @State private var unblockAlert: UnblockAlert?

    private var binding: Binding<Bool> {
        Binding(
            get: { isOn },
            set: { isOn in
                authAction =
                    isOn
                    ? .tighten {
                        if !onEnable() {
                            unblockAlert = .updateFailed
                        }
                    }
                    : .weaken { proof in
                        if !onDisable(proof) {
                            unblockAlert = .updateFailed
                        }
                    }
            }
        )
    }

    var body: some View {
        Toggle(title, isOn: binding)
            .protectedAction($authAction, defaultKeyType: defaultKeyType)
            .unblockAlert($unblockAlert)
    }
}
