import SwiftData
import SwiftUI

private struct LiveActivitySyncModifier: ViewModifier {
    @Environment(TimedUnblockService.self) private var timedUnblockService
    @Query(sort: [SortDescriptor(\AppGroup.sortIndex)]) private var groups: [AppGroup]
    @Query private var settingsRows: [Settings]

    private var liveActivityEnabled: Bool {
        settingsRows.first?.showTimedUnblockLiveActivity ?? true
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: timedUnblockService.activeUnblocks) { _, _ in reconcile() }
            .onChange(of: groups.map(\.name)) { _, _ in
                LiveActivityManager.updateTitles(groups: groups, activeUnblocks: timedUnblockService.activeUnblocks)
            }
            .onChange(of: liveActivityEnabled) { _, _ in reconcile() }
            .onAppear { reconcile() }
    }

    private func reconcile() {
        LiveActivityManager.reconcile(
            timedUnblockService: timedUnblockService,
            groups: groups,
            isEnabled: liveActivityEnabled
        )
    }
}

extension View {
    func liveActivitySync() -> some View {
        modifier(LiveActivitySyncModifier())
    }
}
