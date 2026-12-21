import SwiftData
import SwiftUI

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(ScreenTimeService.self) private var screenTimeService
    @Environment(ScheduleService.self) private var scheduleService
    @Environment(TimedUnblockService.self) private var timedUnblockService
    @Environment(EmergencyUnblockService.self) private var emergencyUnblockService
    @Environment(UsageLimitService.self) private var usageLimitService
    @Query private var allSettings: [Settings]
    @Query private var keys: [Key]
    @Query private var schedules: [BlockSchedule]

    @State private var showConfirmation = false
    @State private var showSuccessAlert = false
    @State private var showFailureAlert = false
    @State private var selectedTab: SettingsTab

    init(initialTab: SettingsTab = .general) {
        _selectedTab = State(initialValue: initialTab)
    }

    private var settings: Settings {
        allSettings.unwrapped
    }

    private var availableKeyTypes: [KeyType] {
        KeyType.allCases.filter { type in keys.contains { $0.type == type } }
    }

    var body: some View {
        NavigationStack {
            tabView
                .toolbar {
                    if #available(iOS 26.0, *) {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button(role: .close) { dismiss() }
                        }
                    } else {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Close") { dismiss() }
                        }
                    }
                }
                .alert("Emergency Unblock", isPresented: $showConfirmation) {
                    Button("Unblock All Apps", role: .destructive, action: performEmergencyUnblock)
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text(
                        "This will immediately remove all app blocks. Each unblock regenerates after 6 months. You have \(settings.emergencyUnblocksAvailable) remaining."
                    )
                }
                .alert("All Apps Unblocked", isPresented: $showSuccessAlert) {
                    Button("OK", role: .cancel) {}
                } message: {
                    Text(
                        "All app blocks have been removed. You have \(settings.emergencyUnblocksAvailable) emergency unblock\(settings.emergencyUnblocksAvailable == 1 ? "" : "s") remaining."
                    )
                }
                .alert("Couldn't Unblock", isPresented: $showFailureAlert) {
                    Button("OK", role: .cancel) {}
                } message: {
                    Text("Couldn't remove your blocks right now. Try again.")
                }
        }
    }

    @ViewBuilder
    private var tabView: some View {
        if #available(iOS 18.0, *) {
            TabView(selection: $selectedTab) {
                Tab(SettingsTab.general.title, systemImage: SettingsTab.general.icon, value: SettingsTab.general) {
                    GeneralSettingsView(
                        settings: settings,
                        availableKeyTypes: availableKeyTypes
                    )
                    .navigationTitle(SettingsTab.general.title)
                }

                Tab(SettingsTab.emergencyUnblock.title, systemImage: SettingsTab.emergencyUnblock.icon, value: SettingsTab.emergencyUnblock) {
                    EmergencyUnblockView(
                        settings: settings,
                        showConfirmation: $showConfirmation,
                        performEmergencyUnblock: performEmergencyUnblock
                    )
                    .navigationTitle("Emergency Unblock")
                }

                Tab(SettingsTab.faq.title, systemImage: SettingsTab.faq.icon, value: SettingsTab.faq) {
                    FAQView()
                        .navigationTitle("FAQ")
                }

                Tab(SettingsTab.donation.title, systemImage: SettingsTab.donation.icon, value: SettingsTab.donation) {
                    DonationView()
                        .navigationTitle("Donate")
                }
            }
        } else {
            TabView(selection: $selectedTab) {
                GeneralSettingsView(
                    settings: settings,
                    availableKeyTypes: availableKeyTypes
                )
                .navigationTitle(SettingsTab.general.title)
                .tabItem { Label(SettingsTab.general.title, systemImage: SettingsTab.general.icon) }
                .tag(SettingsTab.general)

                EmergencyUnblockView(
                    settings: settings,
                    showConfirmation: $showConfirmation,
                    performEmergencyUnblock: performEmergencyUnblock
                )
                .navigationTitle("Emergency Unblock")
                .tabItem { Label(SettingsTab.emergencyUnblock.title, systemImage: SettingsTab.emergencyUnblock.icon) }
                .tag(SettingsTab.emergencyUnblock)

                FAQView()
                    .navigationTitle("FAQ")
                    .tabItem { Label(SettingsTab.faq.title, systemImage: SettingsTab.faq.icon) }
                    .tag(SettingsTab.faq)

                DonationView()
                    .navigationTitle("Donate")
                    .tabItem { Label(SettingsTab.donation.title, systemImage: SettingsTab.donation.icon) }
                    .tag(SettingsTab.donation)
            }
        }
    }

    private func performEmergencyUnblock() {
        guard
            BlockActions.emergencyUnblock(
                schedules: schedules,
                screenTimeService: screenTimeService,
                timedUnblockService: timedUnblockService,
                scheduleService: scheduleService,
                usageLimitService: usageLimitService,
                recordUse: { emergencyUnblockService.record(into: settings) }
            )
        else {
            showFailureAlert = true
            return
        }
        showSuccessAlert = true
    }
}
