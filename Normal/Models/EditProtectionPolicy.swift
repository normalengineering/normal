import Foundation

nonisolated enum EditSessionState: Equatable, Sendable {
    case blocked
    case timed(endDate: Date)
    case permanent
    case recovery
}

nonisolated enum EditProtectionState: Equatable, Sendable {
    case open
    case sessionActive(endDate: Date?)
    case checkingBlocks
    case requiresKey
    case requiresUnblockAll

    var isBlocked: Bool {
        switch self {
        case .open, .sessionActive: false
        case .checkingBlocks, .requiresKey, .requiresUnblockAll: true
        }
    }
}

enum EditAccessPurpose {
    case standard
    case addingGlobalKey
    case appPicker
}

enum EditProtectionPolicy {
    static func state(
        mode: EditProtectionMode,
        session: EditSessionState,
        keys: [Key],
        activeShieldCount: @autoclosure () -> Int,
        purpose: EditAccessPurpose = .standard,
        now: Date = .now,
        availableKeyTypes: [KeyType]? = nil
    ) -> EditProtectionState {
        let hasKey =
            (mode == .requireKey || purpose == .addingGlobalKey)
            && Key.hasUsableGlobalKey(in: keys, availableKeyTypes: availableKeyTypes)
        if purpose == .addingGlobalKey, !hasKey { return .open }
        let isClear = activeShieldCount() == 0
        if purpose == .appPicker {
            guard mode == .requireKey, hasKey else { return isClear ? .open : .requiresUnblockAll }
            if session == .recovery { return isClear ? .open : .requiresKey }
        } else {
            guard isClear else { return .requiresUnblockAll }
            guard mode == .requireKey else { return .open }
        }
        switch session {
        case .permanent, .recovery:
            return .sessionActive(endDate: nil)
        case .timed(let endDate) where endDate > now:
            return .sessionActive(endDate: endDate)
        case .blocked, .timed:
            return hasKey ? .requiresKey : .open
        }
    }

    static func modeChangeAccess(
        from current: EditProtectionMode,
        to target: EditProtectionMode,
        session: EditSessionState,
        keys: [Key],
        activeShieldCount: @autoclosure () -> Int,
        now: Date = .now
    ) -> EditProtectionState {
        guard current == .requireKey, target == .unblockAll else { return .open }
        return state(
            mode: current,
            session: session,
            keys: keys,
            activeShieldCount: activeShieldCount(),
            now: now
        )
    }
}
