import Foundation
import Observation
import SwiftData
import UIKit

struct EditUnblockGrant: Identifiable {
    let id = UUID()

    let checkID: UUID

    init?(proof: KeyProof, checkID: UUID) {
        guard proof.coversAllApps else { return nil }
        self.checkID = checkID
    }
}

@MainActor
@Observable
final class EditSessionService {
    private static let modeKey = "editSession.mode"
    private static let endDateKey = "editSession.endDate"
    private static let timedValue = "timed"
    private static let recoveryValue = "permanent"
    private static let verifiedPermanentValue = "verifiedPermanent"
    private static let maxSleepInterval: TimeInterval = 86_400

    private let defaults: UserDefaults
    private let clock: () -> Date
    private let sleep: @MainActor (Duration) async throws -> Void
    @ObservationIgnored private let notificationCenter: NotificationCenter
    @ObservationIgnored private var expirationTask: Task<Void, Never>?
    @ObservationIgnored private var observerTokens: [any NSObjectProtocol] = []

    @ObservationIgnored private var expiryPending = false
    private var grantedSession: EditSessionState = .blocked {
        didSet { expiryPending = false }
    }

    var state: EditSessionState {
        let session = grantedSession
        return expiryPending ? .blocked : session
    }

    init(
        defaults: UserDefaults = .standard,
        clock: @escaping () -> Date = { .now },
        sleep: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        notificationCenter: NotificationCenter = .default
    ) {
        self.defaults = defaults
        self.clock = clock
        self.sleep = sleep
        self.notificationCenter = notificationCenter
        restoreState()
        observeNotifications()
    }

    isolated deinit {
        expirationTask?.cancel()
        for token in observerTokens {
            notificationCenter.removeObserver(token)
        }
    }

    func unblock(for length: UnblockLength, grant _: EditUnblockGrant) {
        switch length {
        case .timed(let duration):
            let endDate = clock().addingTimeInterval(duration.timeInterval)
            grantedSession = .timed(endDate: endDate)
            defaults.set(Self.timedValue, forKey: Self.modeKey)
            defaults.set(endDate.timeIntervalSinceReferenceDate, forKey: Self.endDateKey)
            scheduleExpiration(at: endDate)
        case .permanent:
            activatePermanentSession(verified: true)
        }
    }

    func grantEmergencyAccess() {
        activatePermanentSession(verified: false)
    }

    func block() {
        clearSession()
        grantedSession = .blocked
    }

    private func clearSession() {
        cancelExpiration()
        defaults.removeObject(forKey: Self.modeKey)
        defaults.removeObject(forKey: Self.endDateKey)
    }

    private func session(at now: Date) -> EditSessionState {
        let current = state
        guard case .timed(let endDate) = current, now >= endDate else { return current }
        clearSession()
        expiryPending = true
        Task { [weak self] in
            guard let self, self.expiryPending else { return }
            self.grantedSession = .blocked
        }
        return .blocked
    }

    func refresh() {
        if case .timed(let endDate) = state {
            scheduleExpiration(at: endDate)
        }
    }

    func access(
        mode: EditProtectionMode,
        keys: [Key],
        activeShieldCount: @autoclosure () -> Int,
        purpose: EditAccessPurpose = .standard
    ) -> EditProtectionState {
        let now = clock()
        return EditProtectionPolicy.state(
            mode: mode,
            session: session(at: now),
            keys: keys,
            activeShieldCount: activeShieldCount(),
            purpose: purpose,
            now: now
        )
    }

    func modeChangeAccess(
        from current: EditProtectionMode,
        to target: EditProtectionMode,
        keys: [Key],
        activeShieldCount: @autoclosure () -> Int
    ) -> EditProtectionState {
        let now = clock()
        return EditProtectionPolicy.modeChangeAccess(
            from: current,
            to: target,
            session: session(at: now),
            keys: keys,
            activeShieldCount: activeShieldCount(),
            now: now
        )
    }

    func requestModeChange(
        to mode: EditProtectionMode, settings: Settings, keys: [Key], screenTime: any ScreenTimeProviding, timers: TimedUnblockService,
        onSaveFailure: @escaping () -> Void = {}
    ) -> ProtectedAction? {
        let current = settings.editProtectionMode
        guard mode != current, mode != .requireKey || Key.hasUsableGlobalKey(in: keys) else { return nil }

        func access() -> EditProtectionState {
            modeChangeAccess(from: current, to: mode, keys: keys, activeShieldCount: screenTime.activeShieldCount())
        }

        func apply() {
            guard let context = settings.modelContext else {
                onSaveFailure()
                return
            }
            let original = settings.editProtectionRawValue
            settings.editProtectionMode = mode
            do {
                try context.save()
                if mode == .unblockAll { block() }
            } catch {
                settings.editProtectionRawValue = original
                onSaveFailure()
            }
        }

        guard mode == .unblockAll else {
            block()
            apply()
            return nil
        }

        guard let checkID = screenTime.blockCheckID else { return nil }
        func ifStoreClear(_ action: () -> Void) {
            guard screenTime.blockCheckID == checkID else { return }
            let result: Void? = try? timers.withLock {
                try timers.checkSavedSelection(screenTime: screenTime)
                if screenTime.reconcileForEditing(at: timers.now, onFailure: onSaveFailure) {
                    action()
                }
            }
            if result == nil { onSaveFailure() }
        }

        var request: ProtectedAction?
        ifStoreClear {
            switch access() {
            case .open, .sessionActive:
                apply()
            case .requiresKey:
                request = .weaken { proof in
                    guard proof.coversAllApps else { return }
                    ifStoreClear(apply)
                }
            case .checkingBlocks, .requiresUnblockAll:
                break
            }
        }
        return request
    }

    private func activatePermanentSession(verified: Bool) {
        cancelExpiration()
        grantedSession = verified ? .permanent : .recovery
        defaults.set(verified ? Self.verifiedPermanentValue : Self.recoveryValue, forKey: Self.modeKey)
        defaults.removeObject(forKey: Self.endDateKey)
    }

    private func restoreState() {
        switch defaults.string(forKey: Self.modeKey) {
        case Self.recoveryValue:
            grantedSession = .recovery
        case Self.verifiedPermanentValue:
            grantedSession = .permanent
        case Self.timedValue:
            guard let timestamp = defaults.object(forKey: Self.endDateKey) as? Double,
                timestamp.isFinite,
                timestamp >= Date.distantPast.timeIntervalSinceReferenceDate,
                timestamp <= Date.distantFuture.timeIntervalSinceReferenceDate
            else {
                block()
                return
            }
            let endDate = Date(timeIntervalSinceReferenceDate: timestamp)
            grantedSession = .timed(endDate: endDate)
            scheduleExpiration(at: endDate)
        default:
            break
        }
    }

    private func observeNotifications() {
        let names: [Notification.Name] = [
            .NSSystemClockDidChange,
            UIApplication.didBecomeActiveNotification,
        ]
        observerTokens = names.map { name in
            notificationCenter.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                if Thread.isMainThread {
                    MainActor.assumeIsolated {
                        self?.refresh()
                    }
                } else {
                    Task { @MainActor [weak self] in
                        self?.refresh()
                    }
                }
            }
        }
    }

    private func scheduleExpiration(at endDate: Date) {
        cancelExpiration()
        guard expirationDelay(until: endDate) != nil else { return }
        let sleep = self.sleep
        expirationTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let delay = self?.expirationDelay(until: endDate) else { return }
                do {
                    try await sleep(delay)
                } catch {
                    return
                }
            }
        }
    }

    private func expirationDelay(until endDate: Date) -> Duration? {
        let remaining = endDate.timeIntervalSince(clock())
        guard remaining.isFinite, remaining > 0 else {
            block()
            return nil
        }
        return .seconds(min(remaining, Self.maxSleepInterval))
    }

    private func cancelExpiration() {
        expirationTask?.cancel()
        expirationTask = nil
    }
}
