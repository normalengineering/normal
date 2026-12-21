import Foundation
import SwiftData

struct IntentContext {
    let container: ModelContainer
    let screenTimeService: any ScreenTimeProviding
    let timedUnblockService: TimedUnblockService

    private var context: ModelContext {
        container.mainContext
    }

    func validatedSettings(requiringKey: Bool, groupID: UUID? = nil) throws -> Settings {
        let settings = try context.fetch(FetchDescriptor<Settings>()).first
        let hasCompletedOnboarding = settings?.hasCompletedOnboarding == true
        if requiringKey {
            try BlockActions.validate(
                isAuthorized: screenTimeService.isAuthorizedNow,
                hasCompletedOnboarding: hasCompletedOnboarding,
                keys: keys(),
                groupID: groupID
            )
        } else {
            try BlockActions.validateSetup(
                isAuthorized: screenTimeService.isAuthorizedNow,
                hasCompletedOnboarding: hasCompletedOnboarding
            )
        }
        guard let settings else { throw BlockIntentError.setupIncomplete }
        return settings
    }

    func settings() -> Settings? {
        try? context.fetch(FetchDescriptor<Settings>()).first
    }

    func keys() throws -> [Key] {
        try context.fetch(FetchDescriptor<Key>())
    }

    func target(groupID: UUID?, settings: Settings) throws -> UnblockTarget {
        if let groupID {
            return try .group(group(id: groupID))
        }
        return try .all(mainSelection(settings: settings))
    }

    func mainSelection(settings: Settings) throws -> SelectedApps {
        guard let mainSelection = try context.fetch(FetchDescriptor<SelectedApps>()).first,
            mainSelection.hasItemsToBlock(customDomainsEnabled: settings.enableCustomDomains)
        else { throw BlockIntentError.noAppsSelected }
        return mainSelection
    }

    func group(id: UUID) throws -> AppGroup {
        let descriptor = FetchDescriptor<AppGroup>(predicate: #Predicate { $0.id == id })
        guard let group = try context.fetch(descriptor).first else {
            throw BlockIntentError.groupNotFound
        }
        return group
    }

    @discardableResult
    func performAndSync(
        settings: Settings,
        syncsExternalSurfaces: Bool,
        reloadsExternalSurfaces: Bool = true,
        widgetStore: WidgetSharedStore = WidgetSharedStore(),
        action: () throws -> Void
    ) throws -> Bool {
        let groups =
            syncsExternalSurfaces
            ? ((try? context.fetch(FetchDescriptor<AppGroup>(sortBy: [SortDescriptor(\.sortIndex)]))) ?? [])
            : []
        let keys = syncsExternalSurfaces ? ((try? keys()) ?? []) : []
        let completed =
            try timedUnblockService.withLock {
                try action()
                if syncsExternalSurfaces {
                    WidgetSync.sync(
                        groups: groups,
                        keys: keys,
                        settings: settings,
                        screenTimeService: screenTimeService,
                        sharedStore: timedUnblockService.sharedStore,
                        widgetStore: widgetStore,
                        reloadsTimelines: false
                    )
                }
                return true
            } ?? false
        if completed && syncsExternalSurfaces && reloadsExternalSurfaces {
            WidgetSync.reloadTimelines()
            LiveActivityManager.reconcile(
                timedUnblockService: timedUnblockService,
                groups: groups,
                isEnabled: settings.showTimedUnblockLiveActivity
            )
        }
        return completed
    }
}
