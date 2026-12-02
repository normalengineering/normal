import Foundation
import Observation

struct EditUnlockGrant: Identifiable {
    let id = UUID()
    let proof: KeyProof

    init?(proof: KeyProof) {
        guard proof.coversAllApps else { return nil }
        self.proof = proof
    }
}

@MainActor
@Observable
final class EditSessionService {
    private static let modeKey = "editSession.mode"
    private static let endDateKey = "editSession.endDate"
    private static let timedValue = "timed"
    private static let permanentValue = "permanent"

    private let defaults: UserDefaults
    private let clock: () -> Date
    private nonisolated(unsafe) var expirationTask: Task<Void, Never>?

    private(set) var state: EditSessionState = .blocked

    init(
        defaults: UserDefaults = .standard,
        clock: @escaping () -> Date = { .now }
    ) {
        self.defaults = defaults
        self.clock = clock
        restoreState()
    }

    deinit {
        expirationTask?.cancel()
    }

    var isActive: Bool {
        switch state {
        case .blocked: false
        case .permanent: true
        case .timed(let endDate): endDate > clock()
        }
    }

    var endDate: Date? {
        guard case .timed(let endDate) = state, endDate > clock() else { return nil }
        return endDate
    }

    var isPermanent: Bool {
        state == .permanent
    }

    func unblock(for length: UnblockLength, grant _: EditUnlockGrant) {
        switch length {
        case .timed(let duration):
            let endDate = Self.endDate(of: duration, from: clock())
            state = .timed(endDate: endDate)
            defaults.set(Self.timedValue, forKey: Self.modeKey)
            defaults.set(endDate.timeIntervalSinceReferenceDate, forKey: Self.endDateKey)
            scheduleExpiration(at: endDate)
        case .permanent:
            cancelExpiration()
            state = .permanent
            defaults.set(Self.permanentValue, forKey: Self.modeKey)
            defaults.removeObject(forKey: Self.endDateKey)
        }
    }

    func grantEmergencyAccess() {
        cancelExpiration()
        state = .permanent
        defaults.set(Self.permanentValue, forKey: Self.modeKey)
        defaults.removeObject(forKey: Self.endDateKey)
    }

    func block() {
        cancelExpiration()
        state = .blocked
        defaults.removeObject(forKey: Self.modeKey)
        defaults.removeObject(forKey: Self.endDateKey)
    }

    func refresh() {
        switch state {
        case .timed(let endDate) where endDate <= clock():
            block()
        case .timed(let endDate):
            scheduleExpiration(at: endDate)
        case .blocked, .permanent:
            break
        }
    }

    func access(
        mode: EditProtectionMode,
        keys: [Key],
        activeShieldCount: @autoclosure () -> Int,
        allowWhenNoKeys: Bool = false,
        availableKeyTypes: [KeyType] = KeyType.availableOnDevice
    ) -> EditProtectionState {
        EditProtectionPolicy.state(
            mode: mode,
            session: state,
            keys: keys,
            activeShieldCount: activeShieldCount(),
            allowWhenNoKeys: allowWhenNoKeys,
            now: clock(),
            availableKeyTypes: availableKeyTypes
        )
    }

    func modeChangeAccess(
        from current: EditProtectionMode,
        to target: EditProtectionMode,
        keys: [Key],
        activeShieldCount: @autoclosure () -> Int = 0,
        availableKeyTypes: [KeyType] = KeyType.availableOnDevice
    ) -> EditProtectionState {
        EditProtectionPolicy.modeChangeAccess(
            from: current,
            to: target,
            session: state,
            keys: keys,
            activeShieldCount: activeShieldCount(),
            now: clock(),
            availableKeyTypes: availableKeyTypes
        )
    }

    private func restoreState() {
        switch defaults.string(forKey: Self.modeKey) {
        case Self.permanentValue:
            state = .permanent
        case Self.timedValue:
            let timestamp = defaults.double(forKey: Self.endDateKey)
            let endDate = Date(timeIntervalSinceReferenceDate: timestamp)
            if endDate > clock() {
                state = .timed(endDate: endDate)
                scheduleExpiration(at: endDate)
            } else {
                block()
            }
        default:
            state = .blocked
        }
    }

    private func scheduleExpiration(at endDate: Date) {
        cancelExpiration()
        let remaining = endDate.timeIntervalSince(clock())
        guard remaining > 0 else {
            block()
            return
        }
        expirationTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let left = endDate.timeIntervalSince(self.clock())
                guard left > 0 else { break }
                try? await Task.sleep(for: .seconds(left))
            }
            guard !Task.isCancelled, let self else { return }
            self.block()
        }
    }

    private func cancelExpiration() {
        expirationTask?.cancel()
        expirationTask = nil
    }

    private static func endDate(of duration: TimedUnblockDuration, from start: Date) -> Date {
        let end = start.addingTimeInterval(duration.timeInterval).timeIntervalSinceReferenceDate
        return Date(timeIntervalSinceReferenceDate: end.rounded(.down))
    }
}
