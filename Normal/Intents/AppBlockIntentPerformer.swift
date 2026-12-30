import Foundation
import OSLog
import SwiftData

final class AppBlockIntentPerformer: BlockIntentPerforming {
    private let intents: IntentContext
    private let syncsExternalSurfaces: Bool
    private let logger = Logger(subsystem: "com.normalengineering.normal", category: "Intents")

    init(
        container: ModelContainer,
        screenTimeService: any ScreenTimeProviding,
        timedUnblockService: TimedUnblockService,
        syncsExternalSurfaces: Bool = true
    ) {
        intents = IntentContext(
            container: container,
            screenTimeService: screenTimeService,
            timedUnblockService: timedUnblockService
        )
        self.syncsExternalSurfaces = syncsExternalSurfaces
    }

    convenience init(container: ModelContainer, services: AppServices) {
        self.init(
            container: container,
            screenTimeService: services.screenTime,
            timedUnblockService: services.timedUnblock
        )
    }

    func blockAll() throws -> BlockOutcome {
        logger.info("Block intent: all")
        let settings = try intents.validatedSettings(requiringKey: true)
        let mainSelection = try intents.mainSelection(settings: settings)
        let wasAlreadyBlocked =
            intents.screenTimeService.blockStatus(of: .all(mainSelection), settings: settings) == .all
            && intents.timedUnblockService.activeUnblocks.isEmpty

        guard
            BlockActions.blockAll(
                mainSelection: mainSelection,
                settings: settings,
                screenTimeService: intents.screenTimeService,
                timedUnblockService: intents.timedUnblockService
            )
        else {
            throw BlockIntentError.blockFailed
        }
        syncExternalSurfaces(settings: settings)
        return BlockOutcome(name: String(localized: "All Apps"), wasAlreadyBlocked: wasAlreadyBlocked)
    }

    func blockGroup(id: UUID) throws -> BlockOutcome {
        logger.info("Block intent: group")
        let settings = try intents.validatedSettings(requiringKey: true)
        let group = try intents.group(id: id)
        let wasAlreadyBlocked =
            intents.screenTimeService.blockStatus(of: .group(group), settings: settings) == .all
            && !intents.timedUnblockService.isGroupUnblockActive(groupId: id)

        let main = try SelectionConstraint(in: intents.container.mainContext, customDomainsEnabled: settings.enableCustomDomains)
        try BlockActions.blockGroup(
            group,
            in: main,
            screenTimeService: intents.screenTimeService,
            timedUnblockService: intents.timedUnblockService
        )
        syncExternalSurfaces(settings: settings)
        return BlockOutcome(name: group.name, wasAlreadyBlocked: wasAlreadyBlocked)
    }

    private func syncExternalSurfaces(settings: Settings) {
        guard syncsExternalSurfaces else { return }
        intents.syncExternalSurfaces(settings: settings)
    }
}
