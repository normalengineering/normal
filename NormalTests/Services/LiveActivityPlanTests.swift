import ActivityKit
import Foundation
import Testing

@testable import Normal

struct LiveActivityPlanTests {
    @Test func startsActivitiesForNewlyActiveUnblocks() {
        let plan = LiveActivityPlan(activeIDs: ["main", "g1"], runningIDs: [])
        #expect(plan.toStart == ["g1", "main"])
        #expect(plan.toUpdate.isEmpty)
        #expect(plan.toEnd.isEmpty)
    }

    @Test func endsActivitiesForUnblocksNoLongerActive() {
        let plan = LiveActivityPlan(activeIDs: [], runningIDs: ["main", "g1"])
        #expect(plan.toStart.isEmpty)
        #expect(plan.toEnd == ["g1", "main"])
    }

    @Test func updatesActivitiesThatRemainActive() {
        let plan = LiveActivityPlan(activeIDs: ["g1"], runningIDs: ["g1"])
        #expect(plan.toUpdate == ["g1"])
        #expect(plan.toStart.isEmpty)
        #expect(plan.toEnd.isEmpty)
    }

    @Test func mixedStartUpdateEnd() {
        let plan = LiveActivityPlan(activeIDs: ["main", "g2"], runningIDs: ["main", "g1"])
        #expect(plan.toStart == ["g2"])
        #expect(plan.toUpdate == ["main"])
        #expect(plan.toEnd == ["g1"])
    }

    @Test func secondGroupStartsWhileFirstKeepsRunning() {
        let plan = LiveActivityPlan(activeIDs: ["g1", "g2"], runningIDs: ["g1"])
        #expect(plan.toStart == ["g2"])
        #expect(plan.toUpdate == ["g1"])
        #expect(plan.toEnd.isEmpty)
    }

    @Test func cancellingOneOfTwoGroupsEndsOnlyThatActivity() {
        let plan = LiveActivityPlan(activeIDs: ["g2"], runningIDs: ["g1", "g2"])
        #expect(plan.toEnd == ["g1"])
        #expect(plan.toUpdate == ["g2"])
        #expect(plan.toStart.isEmpty)
    }

    @Test func emptyOnBothSidesIsNoOp() {
        let plan = LiveActivityPlan(activeIDs: [], runningIDs: [])
        #expect(plan.toStart.isEmpty && plan.toUpdate.isEmpty && plan.toEnd.isEmpty)
    }

    @Test func systemEndedActivitiesAreNotTreatedAsRunning() {
        #expect(LiveActivityManager.isRunning(.active))
        #expect(LiveActivityManager.isRunning(.stale))
        #expect(!LiveActivityManager.isRunning(.ended))
        #expect(!LiveActivityManager.isRunning(.dismissed))
    }

    @Test func selectRunningExcludesPendingEndAndEndsDuplicates() {
        let snapshots = [
            LiveActivitySnapshot(activityID: "a1", unblockID: "g1"),
            LiveActivitySnapshot(activityID: "b1", unblockID: "g1"),
            LiveActivitySnapshot(activityID: "c1", unblockID: "g1"),
        ]

        let selection = LiveActivityManager.selectRunning(
            from: snapshots,
            endingActivityIDs: ["a1"]
        )

        #expect(selection.keptByUnblockID == ["g1": "b1"])
        #expect(selection.toEndActivityIDs == ["c1"])
    }

    @Test func resolvedTitleUpdatesOnRenameAndPreservesCurrentWhenMissing() {
        #expect(
            LiveActivityManager.resolvedTitle(for: "g1", current: "Social", titles: ["g1": "Socials"]) == "Socials"
        )
        #expect(
            LiveActivityManager.resolvedTitle(for: "g1", current: "Social", titles: [:]) == "Social"
        )
        #expect(
            LiveActivityManager.resolvedTitle(for: "g1", current: nil, titles: [:]) == nil
        )
    }

    @Test func hasActiveTitleChangeTriggersOnlyForRenamedActiveTimers() {
        #expect(
            LiveActivityManager.hasActiveTitleChange(
                activeIDs: ["g1"],
                oldTitles: ["g1": "Social"],
                newTitles: ["g1": "Socials"]
            )
        )
        #expect(
            !LiveActivityManager.hasActiveTitleChange(
                activeIDs: ["g1"],
                oldTitles: ["g1": "Social", "g2": "Video"],
                newTitles: ["g1": "Social", "g2": "Media"]
            )
        )
        #expect(
            !LiveActivityManager.hasActiveTitleChange(
                activeIDs: ["g1"],
                oldTitles: ["g1": "Social"],
                newTitles: [:]
            )
        )
        #expect(
            !LiveActivityManager.hasActiveTitleChange(
                activeIDs: ["g1"],
                oldTitles: ["g1": "Social"],
                newTitles: ["g1": "Social", "g2": "Games"]
            )
        )
    }

    @Test func contentStateDecodesLegacyPayloadWithoutTitle() throws {
        let endDate = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let legacyJSON = Data("{\"endDate\":\(endDate.timeIntervalSinceReferenceDate)}".utf8)
        let decoded = try JSONDecoder().decode(
            TimedUnblockActivityAttributes.ContentState.self,
            from: legacyJSON
        )
        #expect(decoded.endDate == endDate)
        #expect(decoded.title == nil)
    }
}
