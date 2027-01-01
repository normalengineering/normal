import Foundation
import OSLog
import SwiftData

final class AppUnblockIntentPerformer: UnblockIntentPerforming {
    private let intents: IntentContext
    private let unlockInbox: UnlockRequestInbox
    private let locationVerifier: BackgroundLocationVerifier
    private let reloadTimelines: (@MainActor () -> Void)?
    private let logger = Logger(subsystem: "com.normalengineering.normal", category: "Intents")

    init(
        container: ModelContainer,
        screenTimeService: any ScreenTimeProviding,
        timedUnblockService: TimedUnblockService,
        unlockInbox: UnlockRequestInbox,
        locationVerifier: BackgroundLocationVerifier,
        reloadTimelines: (@MainActor () -> Void)? = { WidgetSync.reloadTimelines() }
    ) {
        intents = IntentContext(
            container: container,
            screenTimeService: screenTimeService,
            timedUnblockService: timedUnblockService
        )
        self.unlockInbox = unlockInbox
        self.locationVerifier = locationVerifier
        self.reloadTimelines = reloadTimelines
    }

    convenience init(container: ModelContainer, services: AppServices) {
        self.init(
            container: container,
            screenTimeService: services.screenTime,
            timedUnblockService: services.timedUnblock,
            unlockInbox: services.unlockInbox,
            locationVerifier: BackgroundLocationVerifier(provider: LocationService.shared)
        )
    }

    func unblock(_ request: UnblockRequest) async throws -> UnblockOutcome {
        logger.info("Unblock intent: \(request.groupID == nil ? "all" : "group", privacy: .public)")
        let settings: Settings
        let target: UnblockTarget
        switch try readiness(for: request) {
        case .settled(let outcome):
            return outcome
        case .ready(let readySettings, let readyTarget):
            settings = readySettings
            target = readyTarget
        }

        let keys = try Key.scoped(intents.keys(), toGroup: request.groupID)
        guard keyType(for: request, keys: keys, settings: settings, group: target.group) == .location,
            settings.unblockLength(for: request.duration, group: target.group) != nil
        else { return .continueInApp(.checkKey) }
        let radiusKind = Key.existingLocationKind(in: keys) ?? .unblock

        let location = await locationVerifier.check(keys: keys)
        try Task.checkCancellation()
        let proof: KeyProof
        switch location {
        case .verified:
            proof = KeyProof(keyGroupID: request.groupID)
        case .outOfRange:
            throw UnblockIntentError.notAtLocation(radiusKind)
        case .needsAlways:
            return .continueInApp(.backgroundLocationOff)
        case .needsPrecise:
            return .continueInApp(.preciseLocationOff)
        case .inconclusive:
            return .continueInApp(.noLocationFix)
        case .noLocationKey:
            return .continueInApp(.checkKey)
        }

        switch try readiness(for: request) {
        case .settled(let outcome):
            return outcome
        case .ready(let settings, let target):
            guard let length = settings.unblockLength(for: request.duration, group: target.group),
                let grant = UnblockGrant(target, proof: proof)
            else { return .continueInApp(.checkKey) }
            return try start(grant, for: length, settings: settings)
        }
    }

    func continueInApp(_ request: UnblockRequest) {
        unlockInbox.post(
            UnblockRequest(
                groupID: request.groupID,
                duration: request.duration,
                keyType: keyType(
                    for: request,
                    keys: Key.scoped((try? intents.keys()) ?? [], toGroup: request.groupID),
                    settings: intents.settings(),
                    group: request.groupID.flatMap { try? intents.group(id: $0) }
                )
            ))
    }

    private enum Readiness {
        case ready(Settings, UnblockTarget)
        case settled(UnblockOutcome)
    }

    private func readiness(for request: UnblockRequest) throws -> Readiness {
        let settings = try intents.validatedSettings(requiringKey: false)
        let store = intents.timedUnblockService.sharedStore
        let widgetBefore = store.widgetTimelineState
        let ready = intents.timedUnblockService.refresh(screenTimeService: intents.screenTimeService)
        if widgetBefore != store.widgetTimelineState {
            reloadTimelines?()
        }
        guard ready else { throw UnblockIntentError.unblockFailed }
        let target = try intents.target(groupID: request.groupID, settings: settings)
        let status = intents.screenTimeService.blockStatus(of: target, settings: settings)
        guard target.canUnblock(status: status, timedUnblockService: intents.timedUnblockService) else {
            return .settled(status == .none ? .alreadyUnblocked(name: target.name) : .timedUnblockRunning(name: target.name))
        }
        return .ready(settings, target)
    }

    private func start(_ grant: UnblockGrant, for length: UnblockLength, settings: Settings) throws -> UnblockOutcome {
        do {
            try BlockActions.unblock(
                grant,
                for: length,
                settings: settings,
                screenTimeService: intents.screenTimeService,
                timedUnblockService: intents.timedUnblockService
            )
        } catch {
            logger.error("Unblock intent failed to start: \(error.localizedDescription, privacy: .public)")
            throw UnblockIntentError.unblockFailed
        }
        if let reloadTimelines {
            intents.syncExternalSurfaces(settings: settings, reloadTimelines: reloadTimelines)
        }
        return .unblocked(name: grant.target.name, length: length)
    }

    private func keyType(for request: UnblockRequest, keys: [Key], settings: Settings?, group: AppGroup?) -> KeyType? {
        KeySelectLogic.shortcutKeyType(
            requested: request.keyType,
            defaultKeyType: settings?.defaultKeyType(for: group),
            availableKeyTypes: KeyType.selectable(registered: keys.map(\.type))
        )
    }
}
