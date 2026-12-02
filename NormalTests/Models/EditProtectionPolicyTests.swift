import Foundation
import Testing

@testable import Normal

@MainActor
struct EditProtectionPolicyTests {
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private var globalKey: Key {
        Key(name: "Desk", type: .qr, rawValue: "GLOBAL")
    }

    private func groupKey(groupID: UUID = UUID()) -> Key {
        Key(name: "Social", type: .qr, rawValue: "GROUP", groupID: groupID)
    }

    @Test func requireKeyWithUsableGlobalKeyIgnoresShieldsAndDoesNotEvaluateShieldCount() {
        let keys = [globalKey]
        var evaluatedShieldCount = false

        let blockedState = EditProtectionPolicy.state(
            mode: .requireKey,
            session: .blocked,
            keys: keys,
            activeShieldCount: {
                evaluatedShieldCount = true
                return 0
            }(),
            now: now
        )
        #expect(blockedState == .requiresKey)
        #expect(blockedState.isBlocked)
        #expect(!evaluatedShieldCount)

        let endDate = now.addingTimeInterval(.minutes(15))
        let activeTimed = EditProtectionPolicy.state(
            mode: .requireKey,
            session: .timed(endDate: endDate),
            keys: keys,
            activeShieldCount: {
                evaluatedShieldCount = true
                return 3
            }(),
            now: now
        )
        #expect(activeTimed == .sessionActive(endDate: endDate))
        #expect(!activeTimed.isBlocked)
        #expect(!evaluatedShieldCount)

        let expiredTimed = EditProtectionPolicy.state(
            mode: .requireKey,
            session: .timed(endDate: now),
            keys: keys,
            activeShieldCount: {
                evaluatedShieldCount = true
                return 0
            }(),
            now: now
        )
        #expect(expiredTimed == .requiresKey)
        #expect(!evaluatedShieldCount)

        let permanent = EditProtectionPolicy.state(
            mode: .requireKey,
            session: .permanent,
            keys: keys,
            activeShieldCount: {
                evaluatedShieldCount = true
                return 2
            }(),
            now: now
        )
        #expect(permanent == .sessionActive(endDate: nil))
        #expect(!permanent.isBlocked)
        #expect(!evaluatedShieldCount)
    }

    @Test func requireKeyHonorsActiveSessionEvenWithoutUsableGlobalKey() {
        let onlyGroupKey = [groupKey()]
        let nfcOnly = [Key(name: "Tag", type: .nfc, rawValue: "NFC")]
        let ipadCapabilities: [KeyType] = [.qr, .location]
        let endDate = now.addingTimeInterval(.minutes(15))
        var evaluatedShieldCount = false

        let permanentWithGroupKey = EditProtectionPolicy.state(
            mode: .requireKey,
            session: .permanent,
            keys: onlyGroupKey,
            activeShieldCount: {
                evaluatedShieldCount = true
                return 2
            }(),
            now: now
        )
        #expect(permanentWithGroupKey == .sessionActive(endDate: nil))
        #expect(!evaluatedShieldCount)

        let permanentWithNoKeys = EditProtectionPolicy.state(
            mode: .requireKey,
            session: .permanent,
            keys: [],
            activeShieldCount: {
                evaluatedShieldCount = true
                return 0
            }(),
            now: now
        )
        #expect(permanentWithNoKeys == .sessionActive(endDate: nil))
        #expect(!evaluatedShieldCount)

        let timedOnIpad = EditProtectionPolicy.state(
            mode: .requireKey,
            session: .timed(endDate: endDate),
            keys: nfcOnly,
            activeShieldCount: {
                evaluatedShieldCount = true
                return 2
            }(),
            now: now,
            availableKeyTypes: ipadCapabilities
        )
        #expect(timedOnIpad == .sessionActive(endDate: endDate))
        #expect(!evaluatedShieldCount)

        #expect(
            EditProtectionPolicy.state(
                mode: .requireKey,
                session: .timed(endDate: now),
                keys: onlyGroupKey,
                activeShieldCount: 2,
                now: now
            ) == .requiresUnblockAll)
    }

    @Test func requireKeyWithoutUsableGlobalKeyFallsBackToUnblockAllRules() {
        #expect(
            EditProtectionPolicy.state(
                mode: .requireKey,
                session: .blocked,
                keys: [],
                activeShieldCount: 0,
                now: now
            ) == .open)
        #expect(
            EditProtectionPolicy.state(
                mode: .requireKey,
                session: .blocked,
                keys: [],
                activeShieldCount: 2,
                allowWhenNoKeys: false,
                now: now
            ) == .requiresUnblockAll)
        #expect(
            EditProtectionPolicy.state(
                mode: .requireKey,
                session: .blocked,
                keys: [],
                activeShieldCount: 2,
                allowWhenNoKeys: true,
                now: now
            ) == .open)

        let onlyGroupKey = [groupKey()]
        #expect(
            EditProtectionPolicy.state(
                mode: .requireKey,
                session: .blocked,
                keys: onlyGroupKey,
                activeShieldCount: 0,
                now: now
            ) == .open)
        #expect(
            EditProtectionPolicy.state(
                mode: .requireKey,
                session: .blocked,
                keys: onlyGroupKey,
                activeShieldCount: 1,
                allowWhenNoKeys: true,
                now: now
            ) == .requiresUnblockAll)
    }

    @Test func unblockAllModeDependsOnlyOnActiveShieldsAndAllowWhenNoKeys() {
        let keys = [globalKey]

        #expect(
            EditProtectionPolicy.state(
                mode: .unblockAll,
                session: .permanent,
                keys: keys,
                activeShieldCount: 0,
                now: now
            ) == .open)
        #expect(
            EditProtectionPolicy.state(
                mode: .unblockAll,
                session: .permanent,
                keys: keys,
                activeShieldCount: 1,
                now: now
            ) == .requiresUnblockAll)
        #expect(
            EditProtectionPolicy.state(
                mode: .unblockAll,
                session: .blocked,
                keys: [],
                activeShieldCount: 1,
                allowWhenNoKeys: true,
                now: now
            ) == .open)
        #expect(
            EditProtectionPolicy.state(
                mode: .unblockAll,
                session: .blocked,
                keys: [],
                activeShieldCount: 1,
                allowWhenNoKeys: false,
                now: now
            ) == .requiresUnblockAll)
    }

    @Test func modeChangeAccessRequiresKeyOrUnblockAllWhenDowngradingWithoutAnActiveSession() {
        let keys = [globalKey]
        let onlyGroupKey = [groupKey()]
        var evaluatedShieldCount = false

        let downgrade = EditProtectionPolicy.modeChangeAccess(
            from: .requireKey,
            to: .unblockAll,
            session: .blocked,
            keys: keys,
            activeShieldCount: {
                evaluatedShieldCount = true
                return 0
            }(),
            now: now
        )
        #expect(downgrade == .requiresKey)
        #expect(!evaluatedShieldCount)

        let tighten = EditProtectionPolicy.modeChangeAccess(
            from: .unblockAll,
            to: .requireKey,
            session: .blocked,
            keys: keys,
            activeShieldCount: {
                evaluatedShieldCount = true
                return 3
            }(),
            now: now
        )
        #expect(tighten == .open)
        #expect(!evaluatedShieldCount)

        #expect(
            EditProtectionPolicy.modeChangeAccess(
                from: .requireKey,
                to: .unblockAll,
                session: .blocked,
                keys: [],
                activeShieldCount: 0,
                now: now
            ) == .open)
        #expect(
            EditProtectionPolicy.modeChangeAccess(
                from: .requireKey,
                to: .unblockAll,
                session: .blocked,
                keys: [],
                activeShieldCount: 2,
                now: now
            ) == .requiresUnblockAll)
        #expect(
            EditProtectionPolicy.modeChangeAccess(
                from: .requireKey,
                to: .unblockAll,
                session: .blocked,
                keys: onlyGroupKey,
                activeShieldCount: 0,
                now: now
            ) == .open)
        #expect(
            EditProtectionPolicy.modeChangeAccess(
                from: .requireKey,
                to: .unblockAll,
                session: .blocked,
                keys: onlyGroupKey,
                activeShieldCount: 2,
                now: now
            ) == .requiresUnblockAll)

        let endDate = now.addingTimeInterval(.minutes(15))
        #expect(
            EditProtectionPolicy.modeChangeAccess(
                from: .requireKey,
                to: .unblockAll,
                session: .timed(endDate: endDate),
                keys: keys,
                now: now
            ) == .sessionActive(endDate: endDate))
        #expect(
            EditProtectionPolicy.modeChangeAccess(
                from: .requireKey,
                to: .unblockAll,
                session: .timed(endDate: now),
                keys: keys,
                now: now
            ) == .requiresKey)
        #expect(
            EditProtectionPolicy.modeChangeAccess(
                from: .requireKey,
                to: .unblockAll,
                session: .permanent,
                keys: onlyGroupKey,
                activeShieldCount: 2,
                now: now
            ) == .sessionActive(endDate: nil))
    }

    @Test func unsupportedDeviceKeysFallBackToShieldProtection() {
        let nfcOnly = [Key(name: "Tag", type: .nfc, rawValue: "NFC")]
        let ipadCapabilities: [KeyType] = [.qr, .location]

        #expect(
            EditProtectionPolicy.state(
                mode: .requireKey,
                session: .blocked,
                keys: nfcOnly,
                activeShieldCount: 0,
                now: now,
                availableKeyTypes: ipadCapabilities
            ) == .open)
        #expect(
            EditProtectionPolicy.state(
                mode: .requireKey,
                session: .blocked,
                keys: nfcOnly,
                activeShieldCount: 2,
                now: now,
                availableKeyTypes: ipadCapabilities
            ) == .requiresUnblockAll)
        #expect(
            EditProtectionPolicy.modeChangeAccess(
                from: .requireKey,
                to: .unblockAll,
                session: .blocked,
                keys: nfcOnly,
                activeShieldCount: 0,
                now: now,
                availableKeyTypes: ipadCapabilities
            ) == .open)
        #expect(
            EditProtectionPolicy.modeChangeAccess(
                from: .requireKey,
                to: .unblockAll,
                session: .blocked,
                keys: nfcOnly,
                activeShieldCount: 2,
                now: now,
                availableKeyTypes: ipadCapabilities
            ) == .requiresUnblockAll)
    }
}
