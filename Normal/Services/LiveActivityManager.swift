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

struct LiveActivitySnapshot: Equatable {
    let activityID: String
    let unblockID: String
    let title: String
    let isRunning: Bool
}

struct LiveActivitySelection: Equatable {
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

        func title(for id: String) -> String {
            titles[id] ?? String(localized: "Apps")
        }

        let all = Activity<TimedUnblockActivityAttributes>.activities
        endingActivityIDs.formIntersection(Set(all.filter { isRunning($0.activityState) }.map(\.id)))

        for activity in all where !isRunning(activity.activityState) {
            Task { await activity.end(nil, dismissalPolicy: .immediate) }
        }

        let activitiesByID = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
        let snapshots = all.map {
            LiveActivitySnapshot(
                activityID: $0.id,
                unblockID: $0.attributes.unblockID,
                title: $0.attributes.title,
                isRunning: isRunning($0.activityState)
            )
        }
        let selection = selectRunning(
            from: snapshots,
            endingActivityIDs: endingActivityIDs,
            titles: titles
        )
        for activityID in selection.toEndActivityIDs {
            if let activity = activitiesByID[activityID] {
                end(activity)
            }
        }

        let plan = LiveActivityPlan(
            activeIDs: Set(active.keys),
            runningIDs: Set(selection.keptByUnblockID.keys)
        )

        for id in plan.toEnd {
            guard let activityID = selection.keptByUnblockID[id], let activity = activitiesByID[activityID] else {
                continue
            }
            end(activity)
        }

        for id in plan.toUpdate {
            guard
                let activityID = selection.keptByUnblockID[id],
                let activity = activitiesByID[activityID],
                let endDate = active[id]
            else { continue }
            let desiredTitle = title(for: id)
            let newContent = content(endingAt: endDate)
            if activity.attributes.title != desiredTitle {
                let attributes = TimedUnblockActivityAttributes(
                    title: desiredTitle,
                    unblockID: id,
                    startDate: startDates[id] ?? activity.attributes.startDate
                )
                do {
                    _ = try Activity.request(attributes: attributes, content: newContent)
                    end(activity)
                } catch {
                    Task { await activity.update(newContent) }
                }
            } else {
                Task { await activity.update(newContent) }
            }
        }

        for id in plan.toStart {
            guard let endDate = active[id] else { continue }
            let attributes = TimedUnblockActivityAttributes(
                title: title(for: id),
                unblockID: id,
                startDate: startDates[id] ?? .now
            )
            _ = try? Activity.request(attributes: attributes, content: content(endingAt: endDate))
        }
    }

    static func selectRunning(
        from snapshots: [LiveActivitySnapshot],
        endingActivityIDs: Set<String>,
        titles: [String: String]
    ) -> LiveActivitySelection {
        var keptByID: [String: LiveActivitySnapshot] = [:]
        var toEnd: [String] = []
        for snapshot in snapshots where snapshot.isRunning && !endingActivityIDs.contains(snapshot.activityID) {
            let id = snapshot.unblockID
            if let existing = keptByID[id] {
                let desiredTitle = titles[id] ?? String(localized: "Apps")
                if existing.title != desiredTitle, snapshot.title == desiredTitle {
                    keptByID[id] = snapshot
                    toEnd.append(existing.activityID)
                } else {
                    toEnd.append(snapshot.activityID)
                }
            } else {
                keptByID[id] = snapshot
            }
        }
        return LiveActivitySelection(
            keptByUnblockID: keptByID.mapValues(\.activityID),
            toEndActivityIDs: toEnd
        )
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
        endingAt endDate: Date
    ) -> ActivityContent<TimedUnblockActivityAttributes.ContentState> {
        ActivityContent(
            state: .init(endDate: endDate),
            staleDate: endDate,
            relevanceScore: -endDate.timeIntervalSinceReferenceDate
        )
    }
}
