import SwiftData
import SwiftUI

struct GeneralSettingsView: View {
    @Environment(ScreenTimeService.self) private var screenTimeService
    @Environment(ScheduleService.self) private var scheduleService
    @Environment(TimedUnblockService.self) private var timedUnblockService
    @Query private var schedules: [BlockSchedule]
    @Query private var selectedApps: [SelectedApps]
    @State private var unblockAlert: UnblockAlert?
    let settings: Settings
    let availableKeyTypes: [KeyType]

    private static let defaultPageOptions: [AppTab] = [.home, .groups, .schedules]
    private static let writeReviewURL = URL(string: "https://apps.apple.com/app/id6768861415?action=write-review")!

    var body: some View {
        List {
            blockingSection
            unblockingSection
            websitesSection
            appearanceSection
            aboutSection
            #if DEBUG
                Section("Debug") {
                    NavigationLink("Callback Log") { CallbackLogView() }
                }
            #endif
        }
        .unblockAlert($unblockAlert)
    }

    private var isBlocked: Bool {
        screenTimeService.activeShieldCount() > 0
    }

    private var cannotDisableCustomDomains: Bool {
        settings.enableCustomDomains && isBlocked
    }

    private var customDomainsBinding: Binding<Bool> {
        Binding(
            get: { settings.enableCustomDomains },
            set: { enabled in
                if !enabled, isBlocked {
                    screenTimeService.notifyUpdate()
                    return
                }
                if !BlockActions.setCustomDomainsEnabled(
                    enabled,
                    settings: settings,
                    schedules: schedules,
                    mainSelection: selectedApps.first,
                    screenTimeService: screenTimeService,
                    timedUnblockService: timedUnblockService,
                    scheduleService: scheduleService
                ) {
                    if !enabled, isBlocked {
                        screenTimeService.notifyUpdate()
                    } else {
                        unblockAlert = .updateFailed
                    }
                }
            }
        )
    }

    private var websitesSection: some View {
        Section {
            Toggle(
                "Enable Custom Websites",
                isOn: customDomainsBinding
            )
            .disabled(cannotDisableCustomDomains)
        } header: {
            Text("Websites")
        } footer: {
            if cannotDisableCustomDomains {
                Text("Unblock all apps to turn this off.")
            }
        }
    }

    private var unblockingSection: some View {
        Section {
            NavigationLink {
                UnblockDurationsView(settings: settings)
            } label: {
                CountRow(title: "Unblock Durations", count: settings.unblockDurations.count)
            }
            .accessibilityIdentifier("settings.unblockDurationsLink")

            Picker(
                "Default Duration",
                selection: Binding(
                    get: { settings.defaultDuration },
                    set: { settings.defaultDuration = $0 }
                )
            ) {
                Text("None").tag(TimedUnblockDuration?.none)
                ForEach(settings.unblockDurations) { duration in
                    Text(duration.label).tag(TimedUnblockDuration?.some(duration))
                }
            }
            .adaptivePickerStyle()

            Picker(
                "Default Key",
                selection: Binding(
                    get: {
                        guard let keyType = settings.defaultKeyType,
                            availableKeyTypes.contains(keyType)
                        else { return KeyType?.none }
                        return keyType
                    },
                    set: { settings.defaultKeyType = $0 }
                )
            ) {
                Text("None").tag(KeyType?.none)
                ForEach(availableKeyTypes) { type in
                    Label(type.label, systemImage: type.icon).tag(KeyType?.some(type))
                }
            }
            .adaptivePickerStyle()

            if availableKeyTypes.contains(.location) {
                BackgroundLocationRow()
            }

            Toggle(
                "Live Activity",
                isOn: Bindable(settings).showTimedUnblockLiveActivity
            )
        } header: {
            Text("Unblocking")
        }
    }

    private var blockingSection: some View {
        Section {
            UsageSummaryView()

            AdultContentToggleView(defaultKeyType: settings.defaultKeyType)

            Toggle(
                "Prevent App Deletion on Block All",
                isOn: Bindable(settings).blockAllPreventsAppDelete
            )

            Toggle(
                "Skip Block Without Key Confirmation",
                isOn: Bindable(settings).skipBlockWithoutKeyConfirmation
            )

            HideBlockedAppsToggleView()
        } header: {
            Text("Blocking")
        }
    }

    private var appearanceSection: some View {
        Section {
            Picker(
                "Default Page",
                selection: Binding(
                    get: { settings.defaultTab ?? .home },
                    set: { settings.defaultTab = $0 }
                )
            ) {
                ForEach(Self.defaultPageOptions, id: \.self) { tab in
                    Text(tab.label).tag(tab)
                }
            }
            .adaptivePickerStyle()

            Toggle(
                "Hide Donate Button",
                isOn: Bindable(settings).hideDonateButton
            )
        } header: {
            Text("Appearance")
        }
    }

    private var aboutSection: some View {
        Section {
            Link(destination: Self.writeReviewURL) {
                Label("Rate Normal", systemImage: "star.fill")
            }
            NavigationLink {
                ContactUsView()
            } label: {
                Label("Contact Us", systemImage: "envelope")
            }
        }
    }
}
