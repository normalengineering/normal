import Foundation

enum EditProtectionMode: String, CaseIterable, Identifiable, Hashable, Sendable {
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
        case .unblockAll: String(localized: "All Unblocked")
        case .requireKey: String(localized: "With a Key")
        }
    }

    var description: String {
        switch self {
        case .unblockAll:
            String(localized: "Editing is available whenever no apps are blocked.")
        case .requireKey:
            String(localized: "Scan a global key to unblock editing. Blocked apps stay blocked.")
        }
    }

    var footer: String {
        switch self {
        case .unblockAll:
            String(localized: "When a schedule unblocks all apps, editing becomes available without a key.")
        case .requireKey:
            String(localized: "Protects apps, groups, schedules, and keys even when no apps are blocked.")
        }
    }
}
