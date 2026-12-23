import SwiftData
import SwiftUI

private struct LiveActivitySyncModifier: ViewModifier {
    @Environment(TimedUnblockService.self) private var timedUnblockService
    @Query(sort: [SortDescriptor(\AppGroup.sortIndex)]) private var groups: [AppGroup]
    @Query private var settingsRows: [Settings]

    private var liveActivityEnabled: Bool {
        settingsRows.first?.showTimedUnblockLiveActivity ?? true
    }

    private var groupTitles: [String: String] {
        Dictionary(uniqueKeysWithValues: groups.map { ($0.id.uuidString, $0.name) })
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: timedUnblockService.activeUnblocks) { _, _ in reconcile() }
            .onChange(of: groupTitles) { old, new in
                guard
                    LiveActivityManager.hasActiveTitleChange(
                        activeIDs: Set(timedUnblockService.activeUnblocks.keys),
                        oldTitles: old,
                        newTitles: new
                    )
                else { return }
                reconcile()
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
