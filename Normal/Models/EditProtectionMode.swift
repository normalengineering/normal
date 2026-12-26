import Foundation

enum EditProtectionMode: String, CaseIterable, Identifiable, Sendable {
    case unblockAll = "unblockAll"
    case requireKey = "requireKey"

    var id: String { rawValue }
}
