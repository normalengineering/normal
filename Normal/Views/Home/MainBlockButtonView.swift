import SwiftData
import SwiftUI

struct MainBlockButtonView: View {
    @Environment(ScreenTimeService.self) private var screenTimeService
    @Environment(TimedUnblockService.self) private var timedUnblockService
    @Query private var allSettings: [Settings]

    let mainSelection: SelectedApps
    @Binding var authAction: ProtectedAction?
    let onBlock: @MainActor () -> Void
    let onUnblock: @MainActor (KeyProof) -> Void

    private var settings: Settings {
        allSettings.unwrapped
    }

    private var customDomains: [String] {
        settings.enableCustomDomains ? mainSelection.customDomains : []
    }

    private var blockStatus: BlockStatus {
        screenTimeService.blockStatus(selection: mainSelection.selection, customDomains: customDomains)
    }

    private var canShowBlock: Bool {
        blockStatus != .all && !timedUnblockService.isMainUnblockActive
    }

    private var canShowUnblock: Bool {
        blockStatus.canUnblockAll(timedUnblockActive: timedUnblockService.isMainUnblockActive)
    }

    var body: some View {
        Section {
            if canShowBlock {
                blockRow
            }
            if canShowUnblock {
                unblockRow
            }
        }
    }

    private var blockRow: some View {
        Button {
            authAction = .tighten { onBlock() }
        } label: {
            HStack {
                Label("Block All", systemImage: "lock.fill")
                    .foregroundStyle(.blue)
                Spacer()
            }
        }
        .accessibilityIdentifier("home.blockAll")
        .padding(.vertical, DS.Spacing.sm)
    }

    private var unblockRow: some View {
        Self.unblockAllRow {
            authAction = .weaken { onUnblock($0) }
        }
    }

    static func unblockAllRow(action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Label("Unblock All", systemImage: "lock.open.fill")
                    .foregroundStyle(.red)
                Spacer()
            }
        }
        .accessibilityIdentifier("home.unblockAll")
        .padding(.vertical, DS.Spacing.sm)
    }
}
