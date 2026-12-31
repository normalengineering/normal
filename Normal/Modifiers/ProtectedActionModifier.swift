import SwiftUI

struct ProtectedActionModifier: ViewModifier {
    @Binding var action: ProtectedAction?
    @Binding var alert: UnblockAlert?
    @State private var isKeySheetPresented = false
    var defaultKeyType: KeyType?
    var requestedKeyType: KeyType?
    var keyGroupID: UUID?
    var requestID: UUID?

    func body(content: Content) -> some View {
        content
            .screenTimeGuard(action: $action)
            .keySelect(
                action: $action,
                defaultKeyType: defaultKeyType,
                requestedKeyType: requestedKeyType,
                keyGroupID: keyGroupID,
                requestID: requestID,
                isKeySheetPresented: $isKeySheetPresented
            )
            .unblockAlert(isKeySheetPresented ? .constant(nil) : $alert)
    }
}

extension View {
    func protectedAction(
        _ action: Binding<ProtectedAction?>,
        alert: Binding<UnblockAlert?>,
        defaultKeyType: KeyType? = nil,
        requestedKeyType: KeyType? = nil,
        keyGroupID: UUID? = nil,
        requestID: UUID? = nil
    ) -> some View {
        modifier(
            ProtectedActionModifier(
                action: action,
                alert: alert,
                defaultKeyType: defaultKeyType,
                requestedKeyType: requestedKeyType,
                keyGroupID: keyGroupID,
                requestID: requestID
            ))
    }
}
