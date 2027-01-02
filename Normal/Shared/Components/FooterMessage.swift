import SwiftUI

struct FooterMessage: View {
    let text: LocalizedStringKey

    var body: some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .dynamicTypeSize(...DynamicTypeSize.accessibility2)
            .frame(maxWidth: .infinity)
            .padding()
    }
}

enum BlockedMessage {
    static let checking: LocalizedStringKey = "Checking your blocks…"
    static let groups: LocalizedStringKey = "Unblock all apps to add or edit groups."
    static let schedules: LocalizedStringKey = "Unblock all apps to add or edit schedules."
    static let keys: LocalizedStringKey = "Unblock all apps to add or delete keys."
    static let deleteKeys: LocalizedStringKey = "Unblock all apps to delete keys."
    static let customDomains: LocalizedStringKey = "Unblock all apps to remove custom domains."
    static let noGlobalKeyForGroups: LocalizedStringKey = "Add a key in the Keys tab to manage groups."
    static let noGlobalKeyForSchedules: LocalizedStringKey = "Add a key in the Keys tab to manage schedules."

    static func websites(_ state: EditProtectionState, missingKey: LocalizedStringKey) -> LocalizedStringKey {
        switch state {
        case .checkingBlocks: checking
        case .requiresKey: "Unblock editing to change websites."
        case .requiresUnblockAll: "Unblock all apps to change websites."
        case .open, .sessionActive: missingKey
        }
    }

    static func managingGroups(isBlocked: Bool, hasGlobalKey: Bool) -> LocalizedStringKey? {
        if isBlocked {
            groups
        } else if !hasGlobalKey {
            noGlobalKeyForGroups
        } else {
            nil
        }
    }

    static func managingSchedules(isBlocked: Bool, hasGlobalKey: Bool) -> LocalizedStringKey? {
        if isBlocked {
            schedules
        } else if !hasGlobalKey {
            noGlobalKeyForSchedules
        } else {
            nil
        }
    }
}

extension View {
    @ViewBuilder
    func bottomFooter(@ViewBuilder _ footer: () -> some View) -> some View {
        if #available(iOS 26.0, *) {
            safeAreaBar(edge: .bottom) { footer().background(.bar) }
        } else {
            safeAreaInset(edge: .bottom) { footer().background(.bar) }
        }
    }
}
