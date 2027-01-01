import SwiftData
import SwiftUI

struct ContentView: View {
    @Environment(ScreenTimeService.self) private var screenTimeService
    @Environment(OnboardingService.self) private var onboardingService
    @Environment(TimedUnblockService.self) private var timedUnblockService
    @Environment(ScheduleService.self) private var scheduleService
    @Environment(EmergencyUnblockService.self) private var emergencyUnblockService
    @Environment(UsageLimitService.self) private var usageLimitService
    @Environment(\.scenePhase) private var scenePhase
    @Query private var allSettings: [Settings]
    @Environment(\.modelContext) private var modelContext
    @Query private var usageLimits: [UsageLimit]

    @State private var navigationCoordinator = NavigationCoordinator()

    private var settings: Settings? {
        allSettings.first
    }

    var body: some View {
        ZStack {
            MainTabView(selectedTab: $navigationCoordinator.selectedTab)
                .editUnblockHost()
            if onboardingService.isOnboardingActive {
                OnboardingOverlayView()
            }
        }
        .widgetActionResponder(coordinator: navigationCoordinator)
        .liveActivitySync()
        .sheet(isPresented: $navigationCoordinator.isSettingsPresented, onDismiss: navigationCoordinator.settingsDidDismiss) {
            SettingsView(initialTab: navigationCoordinator.settingsInitialTab)
        }
        .environment(\.navigationCoordinator, navigationCoordinator)
        .onChange(of: onboardingService.requiredTab) { _, newTab in
            if let newTab {
                navigationCoordinator.selectedTab = newTab
            }
        }
        .onChange(of: onboardingService.isOnboardingActive, onOnboardingCompleted)
        .onChange(of: usageLimits.count) { _, _ in reregisterUsageLimits() }
        .onChange(of: settings?.usageLimitConfig) { _, _ in reregisterUsageLimits() }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                Task { await screenTimeService.checkAuthorizationStatus() }
                screenTimeService.notifyUpdate()
                // The monitor extension may have spent a limit while we were away.
                usageLimitService.notifyUpdate()
                reregisterActivities()
            }
        }
        .task(id: shouldRetry) {
            while shouldRetry {
                do {
                    try await Task.sleep(for: .seconds(5))
                } catch {
                    return
                }
                guard !Task.isCancelled, shouldRetry else { return }
                refreshBlocks()
            }
        }
        .onAppear(perform: onAppear)
    }

    private func onAppear() {
        if let settings {
            emergencyUnblockService.reconcile(into: settings)
        }

        if settings?.hasCompletedOnboarding == true {
            refreshBlocks()
            onboardingService.isOnboardingActive = false
            onboardingService.currentStep = .complete
            navigationCoordinator.selectedTab = settings?.defaultTab ?? .home
        }
        Task {
            let wasAuthorized = screenTimeService.isAuthorizedNow
            await screenTimeService.checkAuthorizationStatus()
            if settings?.hasCompletedOnboarding == true {
                let authorized = await screenTimeService.ensureAuthorized()
                if authorized && !wasAuthorized && scenePhase == .active { refreshBlocks() }
                reregisterUsageLimits()
            }
        }
    }

    private var shouldRetry: Bool {
        guard scenePhase == .active else { return false }
        if screenTimeService.isCheckingBlocks { return true }
        return scheduleService.needsMonitoringRetry
            && screenTimeService.authorizationState == .authorized && screenTimeService.isAuthorizedNow
    }

    private func refreshBlocks() {
        scheduleService.refreshBlocks(in: modelContext, screenTime: screenTimeService, timers: timedUnblockService)
    }

    private func reregisterActivities() {
        guard settings?.hasCompletedOnboarding == true else { return }
        refreshBlocks()
        reregisterUsageLimits()
    }

    private func reregisterUsageLimits() {
        guard let settings, settings.hasCompletedOnboarding else { return }
        usageLimitService.registerAll(usageLimits, config: settings.usageLimitConfig)
    }

    private func onOnboardingCompleted(_: Bool, _ isActive: Bool) {
        if !isActive, settings?.hasCompletedOnboarding != true {
            settings?.hasCompletedOnboarding = true
            refreshBlocks()
            navigationCoordinator.selectedTab = .appSelect
        }
    }
}
