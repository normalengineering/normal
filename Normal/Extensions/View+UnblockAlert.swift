import SwiftUI

enum UnblockAlert {
    case failed(any Error)
    case blockFailed
    case updateFailed
    case deleteFailed
    case emergencyUnblockFailed
    case mayEndLate

    init?(_ timing: UnblockTiming) {
        guard timing == .mayEndLate else { return nil }
        self = .mayEndLate
    }

    var title: LocalizedStringKey {
        switch self {
        case .failed, .emergencyUnblockFailed: "Couldn't Unblock"
        case .blockFailed: "Couldn't Block"
        case .updateFailed: "Couldn't Save"
        case .deleteFailed: "Couldn't Delete"
        case .mayEndLate: "Unblocked"
        }
    }

    var message: Text {
        switch self {
        case .failed(let error):
            Text(error.localizedDescription)
        case .blockFailed, .updateFailed:
            Text("Couldn't update your block. Try again.")
        case .deleteFailed:
            Text("Couldn't delete this group right now. Try again.")
        case .emergencyUnblockFailed:
            Text("Couldn't remove your blocks right now. Try again.")
        case .mayEndLate:
            Text("iOS only tracks 20 schedules and timers at once, so this unblock may end up to 30 minutes late.")
        }
    }
}

extension View {
    func keyUpdateAlert(_ presented: Binding<Bool>) -> some View {
        alert("Couldn't Update Keys", isPresented: presented) {
            Button("OK", role: .cancel) {}
        }
    }

    func unblockAlert(_ alert: Binding<UnblockAlert?>) -> some View {
        self.alert(
            alert.wrappedValue?.title ?? "",
            isPresented: Binding(
                get: { alert.wrappedValue != nil },
                set: { if !$0 { alert.wrappedValue = nil } }
            ),
            presenting: alert.wrappedValue
        ) { _ in
            Button("OK", role: .cancel) {}
        } message: { alert in
            alert.message
        }
    }
}
