import Foundation
import Testing

@testable import Normal

@MainActor
struct EditSessionServiceTests {
    private final class Clock {
        var now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    }

    private func makeService(
        defaults: UserDefaults? = nil,
        clock: Clock = Clock()
    ) -> (service: EditSessionService, defaults: UserDefaults, clock: Clock) {
        let suite = defaults ?? UserDefaults(suiteName: "edit-session-test-\(UUID().uuidString)")!
        return (EditSessionService(defaults: suite, clock: { clock.now }), suite, clock)
    }

    private func globalGrant() throws -> EditUnlockGrant {
        try #require(EditUnlockGrant(proof: KeyProof(keyGroupID: nil)))
    }

    @Test func startsBlockedByDefault() {
        let (service, _, _) = makeService()
        #expect(!service.isActive)
        #expect(service.state == .blocked)
        #expect(service.endDate == nil)
        #expect(!service.isPermanent)
    }

    @Test func timedUnblockActivatesPersistsAndExpiresWhenClockAdvances() throws {
        let (service, defaults, clock) = makeService()
        let start = clock.now

        service.unblock(for: .timed(.fifteenMinutes), grant: try globalGrant())

        #expect(service.isActive)
        #expect(!service.isPermanent)
        #expect(service.endDate == start.addingTimeInterval(.minutes(15)))

        let restored = EditSessionService(defaults: defaults, clock: { clock.now })
        #expect(restored.isActive)
        #expect(restored.endDate == service.endDate)

        clock.now = start.addingTimeInterval(.minutes(15))
        #expect(!service.isActive)
        service.refresh()
        #expect(service.state == .blocked)

        let afterExpiry = EditSessionService(defaults: defaults, clock: { clock.now })
        #expect(!afterExpiry.isActive)
        #expect(afterExpiry.state == .blocked)
    }

    @Test func permanentUnblockPersistsUntilManuallyBlocked() throws {
        let (service, defaults, clock) = makeService()

        service.unblock(for: .permanent, grant: try globalGrant())

        #expect(service.isActive)
        #expect(service.isPermanent)
        #expect(service.endDate == nil)

        clock.now = clock.now.addingTimeInterval(.days(7))
        let restored = EditSessionService(defaults: defaults, clock: { clock.now })
        #expect(restored.isActive)
        #expect(restored.isPermanent)

        restored.block()
        #expect(!restored.isActive)
        #expect(restored.state == .blocked)
        #expect(!EditSessionService(defaults: defaults, clock: { clock.now }).isActive)
    }

    @Test func editUnlockGrantRejectsGroupScopedKeyProof() {
        #expect(EditUnlockGrant(proof: KeyProof(keyGroupID: UUID())) == nil)
        #expect(EditUnlockGrant(proof: KeyProof(keyGroupID: nil)) != nil)
    }

    @Test func emergencyAccessUnblocksEditingWithoutAKeyProof() {
        let (service, defaults, clock) = makeService()

        service.grantEmergencyAccess()

        #expect(service.isActive)
        #expect(service.isPermanent)
        #expect(EditSessionService(defaults: defaults, clock: { clock.now }).isActive)
    }

    @Test func accessReflectsLiveSessionAndClock() throws {
        let (service, _, clock) = makeService()
        let keys = [Key(name: "Desk", type: .qr, rawValue: "GLOBAL")]

        #expect(service.access(mode: .requireKey, keys: keys, activeShieldCount: 0) == .requiresKey)

        service.unblock(for: .timed(.fifteenMinutes), grant: try globalGrant())
        #expect(
            service.access(mode: .requireKey, keys: keys, activeShieldCount: 3)
                == .sessionActive(endDate: clock.now.addingTimeInterval(.minutes(15)))
        )

        clock.now = clock.now.addingTimeInterval(.minutes(15))
        #expect(service.access(mode: .requireKey, keys: keys, activeShieldCount: 0) == .requiresKey)
    }
}
