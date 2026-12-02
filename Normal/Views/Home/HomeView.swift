import StoreKit
import SwiftData
import SwiftUI

struct HomeView: View {
    @Environment(ScreenTimeService.self) private var screenTimeService
    @Environment(TimedUnblockService.self) private var timedUnblockService
    @Environment(AppReviewService.self) private var appReviewService
    @Environment(\.requestReview) private var requestReview

    @Query private var selectedApps: [SelectedApps]
    @Query private var allSettings: [Settings]

    @State private var authAction: ProtectedAction?
    @State private var durationGrant: UnblockGrant?
    @State private var unblockAlert: UnblockAlert?

    private var mainSelection: SelectedApps? {
        selectedApps.first
    }

    private var settings: Settings {
        allSettings.unwrapped
    }

    var body: some View {
        NavigationStack {
            List {
                if let mainSelection, mainSelection.hasItemsToBlock(customDomainsEnabled: settings.enableCustomDomains) {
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
                    BlockStatusView(mainSelection: mainSelection)
                    AppDeleteToggleView()
                } else {
                    Section {
                        Text("Please select apps to block in the selection tab.")
                            .foregroundStyle(.secondary)
                    }
                    if screenTimeService.activeShieldCount() > 0 {
                        Section {
                            Button {
                                authAction = .weaken { proof in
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
                            } label: {
                                Label("Unblock All", systemImage: "lock.open.fill")
                                    .foregroundStyle(.red)
                            }
                            .accessibilityIdentifier("home.unblockAll")
                        }
                    }
                    if screenTimeService.isAppDeleteDisabled {
                        AppDeleteToggleView()
                    }
                }
            }
            .activeEditSessionBar()
            .protectedAction($authAction, defaultKeyType: settings.defaultKeyType)
            .sheet(item: $durationGrant) { grant in
                UnblockDurationSheet(grant: grant) { timing in
                    recordUnblockForReview()
                    unblockAlert = UnblockAlert(timing)
                }
            }
            .unblockAlert($unblockAlert)
            .navigationTitle("Home")
            .settingsToolbar()
        }
    }

    private func blockMain(_ selection: SelectedApps) {
        BlockActions.blockAll(
            mainSelection: selection,
            settings: settings,
            screenTimeService: screenTimeService,
            timedUnblockService: timedUnblockService
        )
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

    private func recordUnblockForReview() {
        appReviewService.recordUnblockEvent { requestReview() }
    }
}
