import ActivityKit
import Foundation
import Testing

@testable import Normal

@MainActor
struct LiveActivityRenameTests {
    @Test(.timeLimit(.minutes(1)))
    func renamingAfterReplacingATimerUsesTheReplacementDeadline() async throws {
        let h = BlockingHarness(mainApps: [1])
        let group = h.group([1])
        let now = Date(timeIntervalSinceReferenceDate: Date.now.timeIntervalSinceReferenceDate.rounded(.down))
        let originalEnd = now.addingTimeInterval(900)
        let replacementEnd = now.addingTimeInterval(1800)
        h.passTime(to: now)
        try h.unblockGroupTimed(group, .fifteenMinutes)
        let attributes = TimedUnblockActivityAttributes(title: group.name, unblockID: group.id.uuidString, startDate: now)
        let activity = try Activity.request(
            attributes: attributes,
            content: ActivityContent(state: .init(endDate: originalEnd), staleDate: originalEnd)
        )
        defer { Task { await activity.end(nil, dismissalPolicy: .immediate) } }
        try h.unblockGroupTimed(group, .thirtyMinutes)
        group.name = "After"
        let updates = activity.contentUpdates
        LiveActivityManager.updateTitles(groups: [group], activeUnblocks: h.timedUnblock.activeUnblocks)
        for await update in updates where update.state.title == group.name {
            #expect(update.state.endDate == replacementEnd)
            return
        }
        Issue.record("The activity ended before the rename appeared")
    }
}
