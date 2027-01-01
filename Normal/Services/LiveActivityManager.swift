import ActivityKit
import Foundation

struct LiveActivityPlan: Equatable {
    let toStart: [String]
    let toUpdate: [String]
    let toEnd: [String]

    init(activeIDs: Set<String>, runningIDs: Set<String>) {
        toStart = activeIDs.subtracting(runningIDs).sorted()
        toUpdate = activeIDs.intersection(runningIDs).sorted()
        toEnd = runningIDs.subtracting(activeIDs).sorted()
    }
}

enum LiveActivityManager {
    @MainActor
    static func reconcile(timedUnblockService: TimedUnblockService, groups: [AppGroup], isEnabled: Bool) {
        var titles = [TimedUnblockService.mainID: String(localized: "All Apps")]
        for group in groups {
            titles[group.id.uuidString] = group.name
        }
        reconcile(
            active: isEnabled ? timedUnblockService.activeUnblocks : [:],
            titles: titles,
            startDates: timedUnblockService.activeUnblockStartDates()
        )
    }

    @MainActor
    static func reconcile(active: [String: Date], titles: [String: String], startDates: [String: Date] = [:]) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }

        let all = Activity<TimedUnblockActivityAttributes>.activities
        for activity in all where !isRunning(activity.activityState) {
            Task { await activity.end(nil, dismissalPolicy: .immediate) }
        }
        let running = all.filter { isRunning($0.activityState) }
        let runningByID = Dictionary(
            running.map { ($0.attributes.unblockID, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let plan = LiveActivityPlan(activeIDs: Set(active.keys), runningIDs: Set(runningByID.keys))

        for id in plan.toEnd {
            guard let activity = runningByID[id] else { continue }
            Task { await activity.end(nil, dismissalPolicy: .immediate) }
        }

        for id in plan.toUpdate {
            guard let activity = runningByID[id], let endDate = active[id] else { continue }
            let title = titles[id] ?? activity.content.state.title
            Task { await activity.update(content(endingAt: endDate, title: title)) }
        }

        for id in plan.toStart {
            guard let endDate = active[id] else { continue }
            let attributes = TimedUnblockActivityAttributes(
                title: titles[id] ?? String(localized: "Apps"),
                unblockID: id,
                startDate: startDates[id] ?? .now
            )
            _ = try? Activity.request(attributes: attributes, content: content(endingAt: endDate))
        }
    }

    @MainActor
    static func updateTitles(groups: [AppGroup], activeUnblocks: [String: Date]) {
        for activity in Activity<TimedUnblockActivityAttributes>.activities where isRunning(activity.activityState) {
            let id = activity.attributes.unblockID
            guard let endDate = activeUnblocks[id], let group = groups.first(where: { $0.id.uuidString == id }) else { continue }
            let renamed = content(endingAt: endDate, title: group.name)
            Task { await activity.update(renamed) }
        }
    }

    static func isRunning(_ state: ActivityState) -> Bool {
        switch state {
        case .ended, .dismissed:
            false
        default:
            true
        }
    }

    private static func content(
        endingAt endDate: Date,
        title: String? = nil
    ) -> ActivityContent<TimedUnblockActivityAttributes.ContentState> {
        ActivityContent(
            state: .init(endDate: endDate, title: title),
            staleDate: endDate,
            relevanceScore: -endDate.timeIntervalSinceReferenceDate
        )
    }
}
