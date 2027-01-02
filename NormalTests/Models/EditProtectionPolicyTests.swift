import Foundation
import Testing

@testable import Normal

@MainActor
struct EditProtectionPolicyTests {
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private let globalKey = Key(name: "Desk", type: .qr, rawValue: "GLOBAL")
    private let groupKey = Key(name: "Social", type: .qr, rawValue: "GROUP", groupID: UUID())
    private let nfcKey = Key(name: "Tag", type: .nfc, rawValue: "NFC")

    private func access(
        _ mode: EditProtectionMode,
        _ session: EditSessionState = .blocked,
        keys: [Key],
        shields: Int,
        purpose: EditAccessPurpose = .standard
    ) -> EditProtectionState {
        EditProtectionPolicy.state(
            mode: mode, session: session, keys: keys, activeShieldCount: shields,
            purpose: purpose, now: now, availableKeyTypes: [.qr, .location]
        )
    }

    @Test func onlyTheAppPickerAcceptsAVerifiedSessionWhileBlocked() {
        let session = EditSessionState.permanent
        #expect(access(.requireKey, session, keys: [globalKey], shields: 1) == .requiresUnblockAll)
        #expect(access(.requireKey, session, keys: [globalKey], shields: 0) == .sessionActive(endDate: nil))
        #expect(access(.requireKey, session, keys: [globalKey], shields: 1, purpose: .appPicker) == .sessionActive(endDate: nil))
    }

    @Test func theAppPickerCannotReleaseBlocksWithoutAUsableGlobalKey() {
        #expect(access(.requireKey, keys: [groupKey], shields: 1, purpose: .appPicker) == .requiresUnblockAll)
        #expect(access(.requireKey, .permanent, keys: [nfcKey], shields: 0, purpose: .appPicker) == .open)
        #expect(access(.requireKey, .permanent, keys: [nfcKey], shields: 1, purpose: .appPicker) == .requiresUnblockAll)
    }

    @Test func theDefaultAppPickerAllowsEditsOnlyWhileTheMainStoreIsClear() {
        #expect(access(.unblockAll, .permanent, keys: [globalKey], shields: 1, purpose: .appPicker) == .requiresUnblockAll)
        #expect(access(.unblockAll, keys: [], shields: 0, purpose: .appPicker) == .open)
    }

    @Test func permanentEditingCannotAddAnotherKeyWhenANewBlockStarts() {
        #expect(access(.requireKey, .permanent, keys: [globalKey], shields: 1, purpose: .addingGlobalKey) == .requiresUnblockAll)
    }

    @Test func aUsableGlobalKeyProtectsEditsEvenWithNoShields() {
        let denied = access(.requireKey, keys: [globalKey], shields: 0)
        #expect(denied == .requiresKey)
        #expect(denied.isBlocked)
    }

    @Test func timedAccessEndsAtTheDeadline() {
        let deadline = now.addingTimeInterval(1)
        let active = access(.requireKey, .timed(endDate: deadline), keys: [globalKey], shields: 0)
        #expect(active == .sessionActive(endDate: deadline))
        #expect(!active.isBlocked)
        #expect(access(.requireKey, .timed(endDate: now), keys: [globalKey], shields: 0) == .requiresKey)
    }

    @Test func removingTheKeyDoesNotRevokeAnExistingSession() {
        let deadline = now.addingTimeInterval(60)
        #expect(access(.requireKey, .permanent, keys: [], shields: 0) == .sessionActive(endDate: nil))
        #expect(access(.requireKey, .timed(endDate: deadline), keys: [nfcKey], shields: 0) == .sessionActive(endDate: deadline))
        #expect(access(.requireKey, .timed(endDate: now), keys: [groupKey], shields: 2) == .requiresUnblockAll)
    }

    @Test func aGroupKeyDoesNotCountAsTheFirstGlobalKey() {
        #expect(access(.requireKey, keys: [groupKey], shields: 0) == .open)
        #expect(access(.requireKey, keys: [groupKey], shields: 1) == .requiresUnblockAll)
        #expect(access(.requireKey, keys: [groupKey], shields: 1, purpose: .addingGlobalKey) == .open)
    }

    @Test func anUnsupportedGlobalKeyAllowsAddingAUsableReplacement() {
        #expect(access(.requireKey, keys: [nfcKey], shields: 0) == .open)
        #expect(access(.requireKey, keys: [nfcKey], shields: 1, purpose: .addingGlobalKey) == .open)
    }

    @Test func defaultModeIgnoresSessionsAndExceptsOnlyTheFirstGlobalKey() {
        #expect(access(.unblockAll, keys: [globalKey], shields: 0) == .open)
        #expect(access(.unblockAll, .permanent, keys: [globalKey], shields: 1, purpose: .addingGlobalKey) == .requiresUnblockAll)
        #expect(access(.unblockAll, keys: [], shields: 1) == .requiresUnblockAll)
        #expect(access(.unblockAll, keys: [], shields: 1, purpose: .addingGlobalKey) == .open)
    }

    @Test func onlyWeakeningProtectionRequiresAccess() {
        func change(
            from current: EditProtectionMode, to target: EditProtectionMode, keys: [Key],
            session: EditSessionState = .blocked, shields: Int = 0
        ) -> EditProtectionState {
            EditProtectionPolicy.modeChangeAccess(
                from: current, to: target, session: session, keys: keys, activeShieldCount: shields, now: now
            )
        }
        #expect(change(from: .unblockAll, to: .requireKey, keys: [globalKey]) == .open)
        #expect(change(from: .requireKey, to: .requireKey, keys: [globalKey]) == .open)
        #expect(change(from: .requireKey, to: .unblockAll, keys: [globalKey]) == .requiresKey)
        #expect(change(from: .requireKey, to: .unblockAll, keys: [], session: .permanent) == .sessionActive(endDate: nil))
        #expect(change(from: .requireKey, to: .unblockAll, keys: [], session: .permanent, shields: 1) == .requiresUnblockAll)
    }
}
