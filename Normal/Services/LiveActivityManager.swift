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
    static let maxTitleUTF8Bytes = 256

    @MainActor
    private static var endingActivityIDs: Set<String> = []
    @MainActor
    private static var lastRequestedTitles: [String: String] = [:]
    @MainActor
    private static var updateTasks: [String: Task<Void, Never>] = [:]

    @MainActor
    static func reconcile(timedUnblockService: TimedUnblockService, groups: [AppGroup], isEnabled: Bool) {
        reconcile(
            active: isEnabled ? timedUnblockService.activeUnblocks : [:],
            titles: titleMap(for: groups),
            startDates: timedUnblockService.activeUnblockStartDates()
        )
    }

    @MainActor
    static func updateTitles(
        for changedIDs: Set<String>,
        timedUnblockService: TimedUnblockService,
        groups: [AppGroup],
        isEnabled: Bool
    ) {
        guard isEnabled, !changedIDs.isEmpty, ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let active = timedUnblockService.activeUnblocks
        let titles = titleMap(for: groups)
        let running = Activity<TimedUnblockActivityAttributes>.activities.filter { isRunning($0.activityState) }
        let runningByID = Dictionary(uniqueKeysWithValues: running.map { ($0.id, $0) })
        pruneTracking(keeping: Set(runningByID.keys))

        let selection = selectRunning(
            from: running.map { LiveActivitySnapshot(activityID: $0.id, unblockID: $0.attributes.unblockID) },
            endingActivityIDs: endingActivityIDs
        )
        for id in changedIDs.sorted() {
            guard let activityID = selection.keptByUnblockID[id],
                let activity = runningByID[activityID],
                let endDate = active[id]
            else { continue }
            let currentTitle = lastRequestedTitles[activity.id] ?? activity.content.state.title
            let nextTitle = resolvedTitle(for: id, current: currentTitle, titles: titles)
            enqueueUpdate(activity: activity, endDate: endDate, title: nextTitle)
        }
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
        pruneTracking(keeping: Set(runningActivitiesByID.keys))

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
            let currentTitle = lastRequestedTitles[activity.id] ?? activity.content.state.title
            let nextTitle = resolvedTitle(for: id, current: currentTitle, titles: titles)
            enqueueUpdate(activity: activity, endDate: endDate, title: nextTitle)
        }

        for id in plan.toStart {
            guard let endDate = active[id] else { continue }
            let startTitle = clampedTitle(titles[id] ?? String(localized: "Apps"))
            let attributes = TimedUnblockActivityAttributes(
                title: startTitle,
                unblockID: id,
                startDate: startDates[id] ?? .now
            )
            if let started = try? Activity.request(
                attributes: attributes,
                content: content(endingAt: endDate, title: startTitle)
            ) {
                lastRequestedTitles[started.id] = startTitle
            }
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

    static func clampedTitle(_ title: String, maxUTF8Bytes: Int = maxTitleUTF8Bytes) -> String {
        guard title.utf8.count > maxUTF8Bytes else { return title }
        var result = ""
        var usedBytes = 0
        for character in title {
            let bytes = character.utf8.count
            guard usedBytes + bytes <= maxUTF8Bytes else { break }
            result.append(character)
            usedBytes += bytes
        }
        return result
    }

    static func resolvedTitle(for id: String, current: String?, titles: [String: String]) -> String? {
        if let updated = titles[id] {
            return clampedTitle(updated)
        }
        return current.map { clampedTitle($0) }
    }

    static func changedActiveTitleIDs(
        activeIDs: Set<String>,
        oldTitles: [String: String],
        newTitles: [String: String]
    ) -> Set<String> {
        Set(
            activeIDs.filter { id in
                guard let updated = newTitles[id] else { return false }
                return oldTitles[id] != updated
            })
    }

    private static func titleMap(for groups: [AppGroup]) -> [String: String] {
        var titles = [TimedUnblockService.mainID: String(localized: "All Apps")]
        for group in groups {
            titles[group.id.uuidString] = group.name
        }
        return titles
    }

    @MainActor
    private static func pruneTracking(keeping runningIDs: Set<String>) {
        endingActivityIDs.formIntersection(runningIDs)
        lastRequestedTitles = lastRequestedTitles.filter { runningIDs.contains($0.key) }
        updateTasks = updateTasks.filter { runningIDs.contains($0.key) }
    }

    @MainActor
    private static func enqueueUpdate(
        activity: Activity<TimedUnblockActivityAttributes>,
        endDate: Date,
        title: String?
    ) {
        if let title {
            lastRequestedTitles[activity.id] = title
        }
        let newContent = content(endingAt: endDate, title: title)
        let previous = updateTasks[activity.id]
        updateTasks[activity.id] = Task {
            await previous?.value
            await activity.update(newContent)
        }
    }

    @MainActor
    private static func end(_ activity: Activity<TimedUnblockActivityAttributes>) {
        guard endingActivityIDs.insert(activity.id).inserted else { return }
        lastRequestedTitles.removeValue(forKey: activity.id)
        let previous = updateTasks.removeValue(forKey: activity.id)
        Task {
            await previous?.value
            await activity.end(nil, dismissalPolicy: .immediate)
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
        title: String?
    ) -> ActivityContent<TimedUnblockActivityAttributes.ContentState> {
        ActivityContent(
            state: .init(endDate: endDate, title: title),
            staleDate: endDate,
            relevanceScore: -endDate.timeIntervalSinceReferenceDate
        )
    }
}
