import Foundation

nonisolated enum EditSessionState: Equatable, Sendable {
    case blocked
    case timed(endDate: Date)
    case permanent
}

nonisolated enum EditProtectionState: Equatable, Sendable {
    case open
    case sessionActive(endDate: Date?)
    case requiresKey
    case requiresUnblockAll

    var isBlocked: Bool {
        switch self {
        case .open, .sessionActive: false
        case .requiresKey, .requiresUnblockAll: true
        }
    }
}

enum EditProtectionPolicy {
    static func hasUsableGlobalKey(
        in keys: [Key],
        availableKeyTypes: [KeyType] = KeyType.availableOnDevice
    ) -> Bool {
        let globalTypes = keys.filter(\.isGlobal).map(\.type)
        return !KeyType.selectable(registered: globalTypes, onDevice: availableKeyTypes).isEmpty
    }

    static func state(
        mode: EditProtectionMode,
        session: EditSessionState,
        keys: [Key],
        activeShieldCount: @autoclosure () -> Int,
        allowWhenNoKeys: Bool = false,
        now: Date = .now,
        availableKeyTypes: [KeyType] = KeyType.availableOnDevice
    ) -> EditProtectionState {
        switch mode {
        case .requireKey:
            switch session {
            case .permanent:
                return .sessionActive(endDate: nil)
            case .timed(let endDate) where endDate > now:
                return .sessionActive(endDate: endDate)
            case .blocked, .timed:
                break
            }
            if hasUsableGlobalKey(in: keys, availableKeyTypes: availableKeyTypes) {
                return .requiresKey
            }
            return fallbackUnblockAllState(
                keys: keys,
                activeShieldCount: activeShieldCount(),
                allowWhenNoKeys: allowWhenNoKeys
            )
        case .unblockAll:
            return fallbackUnblockAllState(
                keys: keys,
                activeShieldCount: activeShieldCount(),
                allowWhenNoKeys: allowWhenNoKeys
            )
        }
    }

    static func modeChangeAccess(
        from current: EditProtectionMode,
        to target: EditProtectionMode,
        session: EditSessionState,
        keys: [Key],
        activeShieldCount: @autoclosure () -> Int = 0,
        now: Date = .now,
        availableKeyTypes: [KeyType] = KeyType.availableOnDevice
    ) -> EditProtectionState {
        guard current == .requireKey, target == .unblockAll else { return .open }
        return state(
            mode: current,
            session: session,
            keys: keys,
            activeShieldCount: activeShieldCount(),
            now: now,
            availableKeyTypes: availableKeyTypes
        )
    }

    private static func fallbackUnblockAllState(
        keys: [Key],
        activeShieldCount: @autoclosure () -> Int,
        allowWhenNoKeys: Bool
    ) -> EditProtectionState {
        if allowWhenNoKeys, keys.isEmpty {
            return .open
        }
        return activeShieldCount() > 0 ? .requiresUnblockAll : .open
    }
}
