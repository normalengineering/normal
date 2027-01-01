import StoreKit
import SwiftData
import SwiftUI

struct HomeView: View {
    @Environment(ScreenTimeService.self) private var screenTimeService
    @Environment(TimedUnblockService.self) private var timedUnblockService
    @Environment(AppReviewService.self) private var appReviewService
    @Environment(\.requestReview) private var requestReview

    @Query private var selectedApps: [SelectedApps]
    @Query private var keys: [Key]
    @Query private var allSettings: [Settings]
    @Query(sort: [SortDescriptor(\UsageLimit.sortIndex)]) private var usageLimits: [UsageLimit]

    @State private var authAction: ProtectedAction?
    @State private var durationGrant: UnblockGrant?
    @State private var unblockAlert: UnblockAlert?

    private var mainSelection: SelectedApps? {
        selectedApps.first
    }

    private var settings: Settings {
        allSettings.unwrapped
    }

    private var hasSelection: Bool {
        mainSelection?.hasItemsToBlock(customDomainsEnabled: settings.enableCustomDomains) == true
    }

    private var hasOrphanedShields: Bool {
        guard screenTimeService.activeShieldCount() > 0 else { return false }
        guard let mainSelection else { return true }
        return screenTimeService.blockStatus(of: .all(mainSelection), settings: settings) == .none
    }

    var body: some View {
        NavigationStack {
            List {
                if let mainSelection, hasSelection, !hasOrphanedShields {
                    TimedUnblockBannerView(
                        authAction: $authAction,
                        onBlockAllNow: { blockMain(mainSelection) }
                    )
                    MainBlockButtonView(
                        mainSelection: mainSelection,
                        authAction: $authAction,
                        onBlock: { blockMain(mainSelection) },
                        onUnblock: { unblockMain(mainSelection, proof: $0) }
                    )
                } else if !hasSelection {
                    Section {
                        Text("Please select apps to block in the selection tab.")
                            .foregroundStyle(.secondary)
                    }
                }
                statusSection
                if hasOrphanedShields {
                    Section {
                        MainBlockButtonView.unblockAllRow {
                            authAction = .weaken { unblockOrphanedShields(proof: $0) }
                        }
                    }
                }
                if hasSelection || screenTimeService.isAppDeleteDisabled {
                    AppDeleteToggleView()
                }
            }
            .activeEditSessionBar()
            .protectedAction($authAction, alert: $unblockAlert, defaultKeyType: settings.defaultKeyType)
            .sheet(item: $durationGrant) { grant in
                UnblockDurationSheet(grant: grant) { timing in
                    recordUnblockForReview()
                    unblockAlert = UnblockAlert(timing)
                }
            }
            .navigationTitle("Home")
            .settingsToolbar()
        }
    }

    @ViewBuilder
    private var statusSection: some View {
        let showsBlockStatus = hasSelection && !hasOrphanedShields
        if screenTimeService.isCheckingBlocks || showsBlockStatus || !usageLimits.isEmpty {
            Section("Status") {
                if screenTimeService.isCheckingBlocks {
                    HStack {
                        ProgressView()
                        Text(BlockedMessage.checking)
                    }
                } else if showsBlockStatus, let mainSelection {
                    BlockStatusView(mainSelection: mainSelection)
                }
                if !usageLimits.isEmpty {
                    DailyLimitStatusView(limits: usageLimits)
                }
            }
        }
    }

    private func blockMain(_ selection: SelectedApps) {
        if !BlockActions.blockAll(
            mainSelection: selection,
            settings: settings,
            screenTimeService: screenTimeService,
            timedUnblockService: timedUnblockService
        ) {
            unblockAlert = .blockFailed
        }
    }

    private func unblockMain(_ selection: SelectedApps, proof: KeyProof) {
        guard let grant = UnblockGrant(.all(selection), proof: proof) else { return }
        guard let duration = settings.defaultDuration else {
            durationGrant = grant
            return
        }
        do {
            let timing = try BlockActions.unblock(
                grant,
                for: .timed(duration),
                settings: settings,
                screenTimeService: screenTimeService,
                timedUnblockService: timedUnblockService
            )
            recordUnblockForReview()
            unblockAlert = UnblockAlert(timing)
        } catch {
            unblockAlert = .failed(error)
        }
    }

    private func unblockOrphanedShields(proof: KeyProof) {
        do {
            try BlockActions.unblockOrphanedShields(
                proof: proof,
                settings: settings,
                screenTimeService: screenTimeService,
                timedUnblockService: timedUnblockService
            )
        } catch {
            unblockAlert = .failed(error)
        }
    }

    private func recordUnblockForReview() {
        appReviewService.recordUnblockEvent { requestReview() }
    }
}
