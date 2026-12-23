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

struct LiveActivitySnapshot {
    let activityID: String
    let unblockID: String
}

struct LiveActivitySelection {
    let keptByUnblockID: [String: String]
    let toEndActivityIDs: [String]
}

enum LiveActivityManager {
    @MainActor
    private static var endingActivityIDs: Set<String> = []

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
        var running: [Activity<TimedUnblockActivityAttributes>] = []
        for activity in all {
            if isRunning(activity.activityState) {
                running.append(activity)
            } else {
                Task { await activity.end(nil, dismissalPolicy: .immediate) }
            }
        }

        let runningActivitiesByID = Dictionary(uniqueKeysWithValues: running.map { ($0.id, $0) })
        endingActivityIDs.formIntersection(Set(runningActivitiesByID.keys))

        let snapshots = running.map {
            LiveActivitySnapshot(activityID: $0.id, unblockID: $0.attributes.unblockID)
        }
        let selection = selectRunning(from: snapshots, endingActivityIDs: endingActivityIDs)
        for activityID in selection.toEndActivityIDs {
            if let activity = runningActivitiesByID[activityID] {
                end(activity)
            }
        }

        let runningByID = selection.keptByUnblockID.compactMapValues { runningActivitiesByID[$0] }
        let plan = LiveActivityPlan(
            activeIDs: Set(active.keys),
            runningIDs: Set(runningByID.keys)
        )

        for id in plan.toEnd {
            if let activity = runningByID[id] {
                end(activity)
            }
        }

        for id in plan.toUpdate {
            guard let activity = runningByID[id], let endDate = active[id] else { continue }
            let nextTitle = resolvedTitle(for: id, current: activity.content.state.title, titles: titles)
            let newContent = content(endingAt: endDate, title: nextTitle)
            Task { await activity.update(newContent) }
        }

        for id in plan.toStart {
            guard let endDate = active[id] else { continue }
            let startTitle = titles[id] ?? String(localized: "Apps")
            let attributes = TimedUnblockActivityAttributes(
                title: startTitle,
                unblockID: id,
                startDate: startDates[id] ?? .now
            )
            _ = try? Activity.request(
                attributes: attributes,
                content: content(endingAt: endDate, title: startTitle)
            )
        }
    }

    static func selectRunning(
        from running: [LiveActivitySnapshot],
        endingActivityIDs: Set<String>
    ) -> LiveActivitySelection {
        var keptByID: [String: String] = [:]
        var toEnd: [String] = []
        for snapshot in running where !endingActivityIDs.contains(snapshot.activityID) {
            if keptByID[snapshot.unblockID] == nil {
                keptByID[snapshot.unblockID] = snapshot.activityID
            } else {
                toEnd.append(snapshot.activityID)
            }
        }
        return LiveActivitySelection(keptByUnblockID: keptByID, toEndActivityIDs: toEnd)
    }

    static func resolvedTitle(for id: String, current: String?, titles: [String: String]) -> String? {
        titles[id] ?? current
    }

    static func hasActiveTitleChange(
        activeIDs: Set<String>,
        oldTitles: [String: String],
        newTitles: [String: String]
    ) -> Bool {
        activeIDs.contains { id in
            guard let updated = newTitles[id] else { return false }
            return oldTitles[id] != updated
        }
    }

    @MainActor
    private static func end(_ activity: Activity<TimedUnblockActivityAttributes>) {
        guard endingActivityIDs.insert(activity.id).inserted else { return }
        Task { await activity.end(nil, dismissalPolicy: .immediate) }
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
        title: String?
    ) -> ActivityContent<TimedUnblockActivityAttributes.ContentState> {
        ActivityContent(
            state: .init(endDate: endDate, title: title),
            staleDate: endDate,
            relevanceScore: -endDate.timeIntervalSinceReferenceDate
        )
    }
}
