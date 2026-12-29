import Foundation

enum EditProtectionMode: String, CaseIterable, Identifiable, Sendable {
    case unblockAll = "unblockAll"
    case requireKey = "requireKey"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .unblockAll: String(localized: "When All Apps Unblocked")
        case .requireKey: String(localized: "With a Key")
        }
    }

    var shortLabel: String {
        switch self {
        case .unblockAll: String(localized: "Unblock All")
        case .requireKey: String(localized: "With a Key")
        }
    }

    var description: String {
        switch self {
        case .unblockAll: String(localized: "Unblock all apps before making changes.")
        case .requireKey: String(localized: "Verify a global key to unblock editing.")
        }
    }

    var footer: String {
        switch self {
        case .unblockAll:
            String(localized: "Editing apps, groups, schedules, and keys requires unblocking all apps first.")
        case .requireKey:
            String(
                localized:
                    "Verify a global key to edit. Saving a new App Select list unblocks all apps and websites. Unblock all apps first to edit groups, schedules, and keys."
            )
        }
    }
}
