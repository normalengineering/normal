import SwiftData

@MainActor
struct ModelEdits {
    let context: ModelContext
    var draft: DraftKeys?
    let screenTime: any ScreenTimeProviding
    let timers: TimedUnblockService
    let hasEditAccess: () -> Bool

    private func perform(_ change: () -> Void) -> Bool {
        let saved = timers.withLock {
            guard timers.canEdit(screenTime: screenTime, at: timers.now, hasEditAccess: hasEditAccess) else { return false }
            change()
            return true
        }
        if saved == nil { screenTime.notifyUpdate() }
        return saved == true
    }

    func insert(_ key: Key) -> Bool {
        if key.isGlobal, let keys = try? context.fetch(FetchDescriptor<Key>()),
            !Key.hasUsableGlobalKey(in: keys), hasEditAccess()
        {
            context.insert(key)
            return true
        }
        return perform {
            if let draft {
                draft.keys.append(key)
            } else {
                context.insert(key)
            }
        }
    }

    func rename(_ key: Key, to name: String) -> Bool {
        perform { key.name = name }
    }

    func delete(_ keys: [Key]) -> Bool {
        perform {
            for key in keys {
                if let draft {
                    draft.keys.removeAll { $0.id == key.id }
                } else {
                    context.delete(key)
                }
            }
        }
    }

    func rename(_ group: AppGroup, to name: String) -> Bool {
        perform {
            group.name = name
            group.lastUpdated = timers.now
        }
    }

    func duplicate(_ schedule: BlockSchedule, among schedules: [BlockSchedule]) -> Bool {
        perform {
            let ordered = schedules.sorted { $0.sortIndex < $1.sortIndex }
            let copy = schedule.duplicate(named: CopyNaming.name(for: schedule.name, existing: schedules.map(\.name)))
            context.insert(copy)
            _ = SortIndexing.insert(copy, after: schedule, in: ordered, sortIndex: \.sortIndex)
        }
    }
}
