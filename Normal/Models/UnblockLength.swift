import Foundation

enum UnblockLength: Hashable, Sendable {
    case timed(TimedUnblockDuration)
    case permanent
}
