import Foundation
import SwiftData
import Testing
import UIKit

@testable import Normal

@MainActor
struct EditSessionServiceTests {
    private final class Clock {
        var now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    }

    private final class Sleeper {
        private var pending: [UUID: CheckedContinuation<Void, Error>] = [:]
        private var waitingForSleep: CheckedContinuation<Duration, Never>?
        private var unconsumed: [Duration] = []

        func sleep(_ duration: Duration) async throws {
            let token = UUID()
            if let waiter = waitingForSleep {
                waitingForSleep = nil
                waiter.resume(returning: duration)
            } else {
                unconsumed.append(duration)
            }
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    if Task.isCancelled {
                        continuation.resume(throwing: CancellationError())
                    } else {
                        pending[token] = continuation
                    }
                }
            } onCancel: {
                Task { @MainActor [weak self] in
                    self?.pending.removeValue(forKey: token)?.resume(throwing: CancellationError())
                }
            }
        }

        func nextSleepDuration() async -> Duration {
            if !unconsumed.isEmpty {
                return unconsumed.removeFirst()
            }
            return await withCheckedContinuation { waitingForSleep = $0 }
        }

        func wakeAll() {
            let continuations = Array(pending.values)
            pending.removeAll()
            for continuation in continuations {
                continuation.resume()
            }
        }
    }

    private func makeService(
        notificationCenter: NotificationCenter = NotificationCenter()
    ) throws -> (
        service: EditSessionService,
        suiteName: String,
        defaults: UserDefaults,
        clock: Clock,
        sleeper: Sleeper,
        notifications: NotificationCenter
    ) {
        let clock = Clock()
        let sleeper = Sleeper()
        let suiteName = "edit-session-test-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        let service = EditSessionService(
            defaults: defaults,
            clock: { clock.now },
            sleep: { try await sleeper.sleep($0) },
            notificationCenter: notificationCenter
        )
        return (service, suiteName, defaults, clock, sleeper, notificationCenter)
    }

    private func globalGrant() throws -> EditUnblockGrant {
        try #require(EditUnblockGrant(proof: KeyProof(keyGroupID: nil), checkID: UUID()))
    }

    @Test func startsBlockedByDefault() throws {
        let (service, suite, defaults, _, _, _) = try makeService()
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(service.state == .blocked)
    }

    @Test func timedUnblockActivatesPersistsAndExpiresWhenClockAdvances() throws {
        let (service, suite, defaults, clock, _, _) = try makeService()
        defer { defaults.removePersistentDomain(forName: suite) }
        let start = clock.now
        let expectedEnd = start.addingTimeInterval(.minutes(15))

        service.unblock(for: .timed(.fifteenMinutes), grant: try globalGrant())

        #expect(service.state == .timed(endDate: expectedEnd))

        let restored = EditSessionService(defaults: defaults, clock: { clock.now }, notificationCenter: NotificationCenter())
        #expect(restored.state == .timed(endDate: expectedEnd))

        clock.now = expectedEnd
        let afterExpiry = EditSessionService(defaults: defaults, clock: { clock.now }, notificationCenter: NotificationCenter())
        #expect(afterExpiry.state == .blocked)

        service.refresh()
        #expect(service.state == .blocked)
    }

    @Test(.timeLimit(.minutes(5)))
    func timedUnblockEndsOnItsOwn() async throws {
        let (service, suite, defaults, clock, sleeper, _) = try makeService()
        defer { defaults.removePersistentDomain(forName: suite) }

        service.unblock(for: .timed(.fifteenMinutes), grant: try globalGrant())

        _ = await sleeper.nextSleepDuration()
        #expect(service.state == .timed(endDate: clock.now.addingTimeInterval(.minutes(15))))

        clock.now = clock.now.addingTimeInterval(.minutes(15))
        sleeper.wakeAll()
        while service.state != .blocked {
            await Task.yield()
        }

        clock.now = clock.now.addingTimeInterval(-60)
        #expect(EditSessionService(defaults: defaults, clock: { clock.now }, notificationCenter: NotificationCenter()).state == .blocked)
    }

    @Test(arguments: [Notification.Name.NSSystemClockDidChange, UIApplication.didBecomeActiveNotification])
    func wallClockAndForegroundNotificationsExpireElapsedSessionImmediately(notificationName: Notification.Name) throws {
        let (service, suite, defaults, clock, _, notifications) = try makeService()
        defer { defaults.removePersistentDomain(forName: suite) }

        service.unblock(for: .timed(.fifteenMinutes), grant: try globalGrant())
        #expect(service.state == .timed(endDate: clock.now.addingTimeInterval(.minutes(15))))

        clock.now = clock.now.addingTimeInterval(.minutes(16))
        notifications.post(name: notificationName, object: nil)

        #expect(service.state == .blocked)
        clock.now = clock.now.addingTimeInterval(-120)
        let restored = EditSessionService(defaults: defaults, clock: { clock.now }, notificationCenter: NotificationCenter())
        #expect(restored.state == .blocked)
    }

    @Test(arguments: [Double.nan, Date.distantPast.timeIntervalSinceReferenceDate - 1, Date.distantFuture.timeIntervalSinceReferenceDate + 1])
    func invalidPersistedTimestampFailsClosedToBlocked(timestamp: Double) throws {
        let suite = "edit-session-test-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        defaults.set("timed", forKey: "editSession.mode")
        defaults.set(timestamp, forKey: "editSession.endDate")

        let service = EditSessionService(
            defaults: defaults, clock: { Date(timeIntervalSinceReferenceDate: 800_000_000) }, notificationCenter: NotificationCenter())

        #expect(service.state == .blocked)
        #expect(defaults.string(forKey: "editSession.mode") == nil)
        #expect(defaults.object(forKey: "editSession.endDate") == nil)
    }

    @Test func permanentUnblockPersistsUntilManuallyBlocked() throws {
        let (service, suite, defaults, clock, _, _) = try makeService()
        defer { defaults.removePersistentDomain(forName: suite) }

        service.unblock(for: .permanent, grant: try globalGrant())

        #expect(service.state == .permanent)

        clock.now = clock.now.addingTimeInterval(.days(7))
        let restored = EditSessionService(defaults: defaults, clock: { clock.now }, notificationCenter: NotificationCenter())
        #expect(restored.state == .permanent)
        let keys = [Key(name: "Desk", type: .qr, rawValue: "GLOBAL")]
        #expect(restored.access(mode: .requireKey, keys: keys, activeShieldCount: 1, purpose: .appPicker) == .sessionActive(endDate: nil))

        restored.block()
        #expect(restored.state == .blocked)
        #expect(EditSessionService(defaults: defaults, clock: { clock.now }, notificationCenter: NotificationCenter()).state == .blocked)
    }

    @Test func editUnblockGrantRejectsGroupScopedKeyProof() {
        #expect(EditUnblockGrant(proof: KeyProof(keyGroupID: UUID()), checkID: UUID()) == nil)
        #expect(EditUnblockGrant(proof: KeyProof(keyGroupID: nil), checkID: UUID()) != nil)
    }

    @Test func emergencyAccessUnblocksEditingWithoutAKeyProof() throws {
        let (service, suite, defaults, clock, _, _) = try makeService()
        defer { defaults.removePersistentDomain(forName: suite) }

        let keys = [Key(name: "Desk", type: .qr, rawValue: "GLOBAL")]
        service.grantEmergencyAccess()

        #expect(service.state == .recovery)
        #expect(service.access(mode: .requireKey, keys: keys, activeShieldCount: 0) == .sessionActive(endDate: nil))
        #expect(service.access(mode: .requireKey, keys: keys, activeShieldCount: 0, purpose: .appPicker) == .open)
        #expect(service.access(mode: .requireKey, keys: keys, activeShieldCount: 1, purpose: .appPicker) == .requiresKey)
        let restored = EditSessionService(defaults: defaults, clock: { clock.now }, notificationCenter: NotificationCenter())
        #expect(restored.state == .recovery)
    }

    @Test func aLegacyPermanentSessionCannotAuthorizeUnblockingFromThePicker() throws {
        let (_, suite, defaults, clock, _, _) = try makeService()
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("permanent", forKey: "editSession.mode")
        let keys = [Key(name: "Desk", type: .qr, rawValue: "GLOBAL")]

        let restored = EditSessionService(defaults: defaults, clock: { clock.now }, notificationCenter: NotificationCenter())

        #expect(restored.access(mode: .requireKey, keys: keys, activeShieldCount: 0) == .sessionActive(endDate: nil))
        #expect(restored.access(mode: .requireKey, keys: keys, activeShieldCount: 0, purpose: .appPicker) == .open)
        #expect(restored.access(mode: .requireKey, keys: keys, activeShieldCount: 1, purpose: .appPicker) == .requiresKey)
    }

    @Test func enablingKeyProtectionPersistsWhileBlocked() throws {
        let (service, suite, defaults, _, _, _) = try makeService()
        defer { defaults.removePersistentDomain(forName: suite) }
        let h = BlockingHarness(mainApps: [1])
        let container = try InMemoryModelContainer.make(storing: h.settings)
        let keys = [Key(name: "Desk", type: .qr, rawValue: "GLOBAL")]
        h.blockAll()

        _ = service.requestModeChange(to: .requireKey, settings: h.settings, keys: keys, screenTime: h.screenTime, timers: h.timedUnblock)

        let saved = try #require(ModelContext(container).fetch(FetchDescriptor<Settings>()).first)
        #expect(saved.editProtectionMode == .requireKey)
    }

    @Test(arguments: [
        (EditProtectionMode.requireKey, EditProtectionMode.unblockAll, EditSessionState.permanent),
        (.unblockAll, .requireKey, .blocked),
    ])
    func failedModeChangeKeepsOnlyAValidSession(from: EditProtectionMode, to: EditProtectionMode, expected: EditSessionState) throws {
        let (service, suite, defaults, _, _, _) = try makeService()
        defer { defaults.removePersistentDomain(forName: suite) }
        let h = BlockingHarness()
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try ReadOnlyModelContainer.make(in: directory) { writer in
            let initial = Settings()
            initial.editProtectionMode = from
            writer.insert(initial)
        }
        let reader = ModelContext(database)
        let settings = try #require(reader.fetch(FetchDescriptor<Settings>()).first)
        let keys = [Key(name: "Desk", type: .qr, rawValue: "GLOBAL")]
        service.unblock(for: .permanent, grant: try globalGrant())
        var failed = false

        _ = service.requestModeChange(to: to, settings: settings, keys: keys, screenTime: h.screenTime, timers: h.timedUnblock) {
            failed = true
        }

        #expect(failed)
        #expect(settings.editProtectionMode == from)
        #expect(EditSessionService(defaults: defaults).state == expected)
    }

    @Test(arguments: [true, false])
    func verificationReportsAnUnavailableBlockState(missingLock: Bool) throws {
        let (service, suite, defaults, _, _, _) = try makeService()
        defer { defaults.removePersistentDomain(forName: suite) }
        let h = BlockingHarness()
        h.settings.editProtectionMode = .requireKey
        let container = try InMemoryModelContainer.make(storing: h.settings)
        let screenTime = FakeScreenTimeService()
        var failed = false
        let pending = try #require(
            service.requestModeChange(
                to: .unblockAll, settings: h.settings, keys: [Key(name: "Desk", type: .qr, rawValue: "GLOBAL")],
                screenTime: screenTime, timers: h.timedUnblock
            ) { failed = true })
        if missingLock {
            h.store.lockURL = nil
        } else {
            screenTime.reconcileResult = false
        }

        pending.run(with: KeyProof(keyGroupID: nil))

        #expect(failed)
        #expect(try ModelContext(container).fetch(FetchDescriptor<Settings>()).first?.editProtectionMode == .requireKey)
    }

    @Test func aBlockStartingDuringKeyVerificationPreventsChangingToUnblockAll() throws {
        let (service, suite, defaults, _, _, _) = try makeService()
        defer { defaults.removePersistentDomain(forName: suite) }
        let h = BlockingHarness(mainApps: [1])
        h.settings.editProtectionMode = .requireKey
        let keys = [Key(name: "Desk", type: .qr, rawValue: "GLOBAL")]
        let container = try InMemoryModelContainer.make(storing: h.settings)
        try h.addSchedule([1], from: (9, 0), minutes: 60, block: true)
        func request() throws -> ProtectedAction {
            try #require(
                service.requestModeChange(to: .unblockAll, settings: h.settings, keys: keys, screenTime: h.screenTime, timers: h.timedUnblock) {
                    Issue.record("A new block already has its own explanation")
                })
        }

        let pending = try request()
        h.passTime(to: h.at(9))
        pending.run(with: KeyProof(keyGroupID: nil))
        try #require(h.settings.editProtectionMode == .requireKey)

        h.passTime(to: h.at(10))
        try request().run(with: KeyProof(keyGroupID: nil))
        let saved = try #require(ModelContext(container).fetch(FetchDescriptor<Settings>()).first)
        #expect(saved.editProtectionMode == .unblockAll)
    }

    @Test func aBlockThatEndsDuringVerificationDoesNotDiscardTheKey() throws {
        let (service, suite, defaults, _, _, _) = try makeService()
        defer { defaults.removePersistentDomain(forName: suite) }
        let h = BlockingHarness(mainApps: [1])
        h.settings.editProtectionMode = .requireKey
        let container = try InMemoryModelContainer.make(storing: h.settings)
        try h.addSchedule([1], from: (9, 0), minutes: 60, block: true)
        let pending = try #require(
            service.requestModeChange(
                to: .unblockAll, settings: h.settings, keys: [Key(name: "Desk", type: .qr, rawValue: "GLOBAL")],
                screenTime: h.screenTime, timers: h.timedUnblock))

        h.wake(at: h.at(9))
        try #require(h.blocked == h.apps(1))
        h.passTime(to: h.at(10))
        pending.run(with: KeyProof(keyGroupID: nil))

        #expect(h.blocked.isEmpty)
        #expect(try ModelContext(container).fetch(FetchDescriptor<Settings>()).first?.editProtectionMode == .unblockAll)
    }

    @Test func anEditSessionCannotLowerProtectionAsABlockStarts() throws {
        let (service, suite, defaults, _, _, _) = try makeService()
        defer { defaults.removePersistentDomain(forName: suite) }
        let h = BlockingHarness(mainApps: [1])
        h.settings.editProtectionMode = .requireKey
        let keys = [Key(name: "Desk", type: .qr, rawValue: "GLOBAL")]
        try h.addSchedule([1], from: (9, 0), minutes: 60, block: true)
        let container = try InMemoryModelContainer.make(storing: h.settings)
        service.unblock(for: .permanent, grant: try globalGrant())

        h.passTime(to: h.at(9))
        _ = service.requestModeChange(to: .unblockAll, settings: h.settings, keys: keys, screenTime: h.screenTime, timers: h.timedUnblock)

        #expect(h.settings.editProtectionMode == .requireKey)
        #expect(try ModelContext(container).fetch(FetchDescriptor<Settings>()).first?.editProtectionMode == .requireKey)
    }

    @Test func accessReflectsLiveSessionAndClock() throws {
        let (service, suite, defaults, clock, _, _) = try makeService()
        defer { defaults.removePersistentDomain(forName: suite) }
        let keys = [Key(name: "Desk", type: .qr, rawValue: "GLOBAL")]

        #expect(service.access(mode: .requireKey, keys: keys, activeShieldCount: 0) == .requiresKey)

        service.unblock(for: .timed(.fifteenMinutes), grant: try globalGrant())
        #expect(
            service.access(mode: .requireKey, keys: keys, activeShieldCount: 0)
                == .sessionActive(endDate: clock.now.addingTimeInterval(.minutes(15)))
        )

        #expect(service.access(mode: .requireKey, keys: keys, activeShieldCount: 1) == .requiresUnblockAll)

        clock.now = clock.now.addingTimeInterval(.minutes(15))
        #expect(service.access(mode: .requireKey, keys: keys, activeShieldCount: 0) == .requiresKey)

        clock.now = clock.now.addingTimeInterval(-60)
        #expect(service.access(mode: .requireKey, keys: keys, activeShieldCount: 0) == .requiresKey)
        let restored = EditSessionService(defaults: defaults, clock: { clock.now }, notificationCenter: NotificationCenter())
        #expect(restored.state == .blocked)
    }

    @Test func aBlockedAppPickerRequiresVerificationAgainAtTheSessionDeadline() throws {
        let (service, suite, defaults, clock, _, _) = try makeService()
        defer { defaults.removePersistentDomain(forName: suite) }
        let keys = [Key(name: "Desk", type: .qr, rawValue: "GLOBAL")]
        func pickerAccess() -> EditProtectionState {
            service.access(mode: .requireKey, keys: keys, activeShieldCount: 1, purpose: .appPicker)
        }

        #expect(pickerAccess() == .requiresKey)
        service.unblock(for: .timed(.fifteenMinutes), grant: try globalGrant())
        let deadline = clock.now.addingTimeInterval(.minutes(15))
        #expect(pickerAccess() == .sessionActive(endDate: deadline))

        clock.now = deadline
        #expect(pickerAccess() == .requiresKey)
    }

    @Test func checkingModeChangeAtExpiryEndsEditingEvenIfTheClockMovesBack() throws {
        let (service, suite, defaults, clock, _, _) = try makeService()
        defer { defaults.removePersistentDomain(forName: suite) }
        let keys = [Key(name: "Desk", type: .qr, rawValue: "GLOBAL")]
        service.unblock(for: .timed(.fifteenMinutes), grant: try globalGrant())

        clock.now = clock.now.addingTimeInterval(.minutes(15))
        #expect(service.modeChangeAccess(from: .requireKey, to: .unblockAll, keys: keys, activeShieldCount: 0) == .requiresKey)

        clock.now = clock.now.addingTimeInterval(-60)
        #expect(service.access(mode: .requireKey, keys: keys, activeShieldCount: 0) == .requiresKey)
    }
}
