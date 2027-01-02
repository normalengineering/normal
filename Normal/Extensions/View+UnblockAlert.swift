import SwiftUI

enum UnblockAlert {
    case failed(any Error)
    case blockFailed
    case updateFailed
    case groupSaveFailed(EditFailure)
    case keySaveFailed(EditFailure)
    case deleteFailed(EditFailure)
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
        case .updateFailed, .groupSaveFailed: "Couldn't Save"
        case .keySaveFailed: "Couldn't Save Key"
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
        case .groupSaveFailed(let failure), .keySaveFailed(let failure), .deleteFailed(let failure):
            Text(failure.localizedDescription)
        case .emergencyUnblockFailed:
            Text("Couldn't remove your blocks right now. Try again.")
        case .mayEndLate:
            Text("iOS only tracks 20 schedules and timers at once, so this unblock may end up to 30 minutes late.")
        }
    }
}

extension View {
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
