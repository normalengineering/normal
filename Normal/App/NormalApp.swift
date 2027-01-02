import AppIntents
import FamilyControls
import SwiftData
import SwiftUI

@main
struct NormalApp: App {
    let modelContainer: ModelContainer
    let services: AppServices

    static let models: [any PersistentModel.Type] = [
        AppGroup.self,
        SelectedApps.self,
        Key.self,
        BlockSchedule.self,
        Settings.self,
        UsageLimit.self,
    ]

    init() {
        let schema = Schema(Self.models)
        let configuration = ModelConfiguration(
            schema: schema,
            isStoredInMemoryOnly: UITestSupport.isActive || UITestSupport.isUnitTestHost
        )
        let container = try! ModelContainer(for: schema, configurations: configuration)

        let context = container.mainContext
        let descriptor = FetchDescriptor<Settings>()
        let isFreshInstall = (try? context.fetchCount(descriptor)) == 0
        if isFreshInstall {
            let settings = Settings()
            settings.hasCompletedOnboarding = UITestSupport.skipOnboarding
            settings.enableCustomDomains = UITestSupport.customDomains || UITestSupport.crowdedSelections
            settings.skipBlockWithoutKeyConfirmation = UITestSupport.skipBypassConfirm
            settings.customUnblockDurationSeconds = UITestSupport.unblockDurationSeconds
            settings.defaultUnblockSeconds = UITestSupport.defaultDurationSeconds
            if let editMode = UITestSupport.editProtectionMode {
                settings.editProtectionMode = editMode
            }
            context.insert(settings)
        }

        if UITestSupport.isActive {
            if !UITestSupport.emptySelection {
                context.insert(
                    SelectedApps(
                        selection: UITestSupport.savedSelection,
                        customDomains: UITestSupport.mainCustomDomains
                    ))
            }
            if !UITestSupport.noKeys {
                context.insert(Key(name: "Test Key", type: .qr, rawValue: UITestSupport.stubScanValue))
            }
            if UITestSupport.seedGroupKey {
                let group = AppGroup(
                    id: UITestSupport.seedGroupID,
                    name: "Test Group",
                    selection: UITestSupport.groupSelection,
                    customDomains: UITestSupport.savedDomains
                )
                context.insert(group)
                context.insert(Key(name: "Group Key", type: .qr, rawValue: "GROUP-VALUE", groupID: group.id))
            }
            if UITestSupport.seedLocationKey {
                context.insert(
                    Key(
                        name: "Test Place",
                        latitude: UITestSupport.locationKeyFarAway ? 40.7484 : 37.33182,
                        longitude: UITestSupport.locationKeyFarAway ? -73.9857 : -122.03118,
                        radiusMeters: 400,
                        radiusKind: .unblock
                    ))
            }
            if UITestSupport.seedSchedule {
                context.insert(
                    BlockSchedule(
                        name: "Test Schedule",
                        selection: UITestSupport.hiddenWebsite ? UITestSupport.savedSelection : FamilyActivitySelection(),
                        startHour: 9,
                        startMinute: 0,
                        durationMinutes: 60,
                        weekdays: [2, 3, 4, 5, 6],
                        shouldBlock: !UITestSupport.hiddenWebsite && !UITestSupport.crowdedSelections,
                        isTimed: false,
                        isEnabled: true,
                        customDomains: UITestSupport.savedDomains
                    ))
            }
            if UITestSupport.seedUsageLimit {
                context.insert(UsageLimit(selection: UITestSupport.usageLimitSelection, minutesPerDay: 45))
            }
            if UITestSupport.seedOlderUsageLimit {
                context.insert(
                    UsageLimit(
                        selection: UITestSupport.usageLimitSelection,
                        minutesPerDay: 45,
                        createdAt: .now - .days(10)
                    ))
            }
        }

        modelContainer = container
        let pendingEdits = configuration.isStoredInMemoryOnly ? nil : PendingEdits(container: container, directory: .applicationSupportDirectory)
        services = AppServices(pendingEdits: pendingEdits)
        if isFreshInstall && !configuration.isStoredInMemoryOnly {
            _ = services.screenTime.startFresh()
        } else {
            MainSelectionEditor.recoverPendingEdits(
                screenTime: services.screenTime, timers: services.timedUnblock, scheduleService: services.schedule)
        }

        let blockPerformer: any BlockIntentPerforming = AppBlockIntentPerformer(
            container: container,
            services: services
        )
        AppDependencyManager.shared.add(dependency: blockPerformer)

        let unblockPerformer: any UnblockIntentPerforming = AppUnblockIntentPerformer(
            container: container,
            services: services
        )
        AppDependencyManager.shared.add(dependency: unblockPerformer)
    }

    var body: some Scene {
        WindowGroup {
            if UITestSupport.isUnitTestHost {
                Color.clear
            } else {
                AppContainer(services: services)
            }
        }
        .modelContainer(modelContainer)
    }
}
