import Foundation
import SwiftData

enum EditFailure: LocalizedError {
    case unblockAll
    case verifyKey
    case unavailable

    init(_ state: EditProtectionState) {
        switch state {
        case .requiresUnblockAll: self = .unblockAll
        case .requiresKey: self = .verifyKey
        case .checkingBlocks, .open, .sessionActive: self = .unavailable
        }
    }

    var errorDescription: String? {
        switch self {
        case .unblockAll: String(localized: "Unblock all apps and websites before editing.")
        case .verifyKey: String(localized: "Tap Unblock Editing and verify your key.")
        case .unavailable: String(localized: "Try again in a moment.")
        }
    }
}

@MainActor
struct ModelEdits {
    let context: ModelContext
    var draft: DraftKeys?
    let screenTime: any ScreenTimeProviding
    let timers: TimedUnblockService
    let editState: () -> EditProtectionState

    func checkedEdit(_ save: (_ hasAccess: () -> Bool) -> Bool) -> EditFailure? {
        var checkedState = EditProtectionState.checkingBlocks
        let saved = save {
            checkedState = editState()
            return !checkedState.isBlocked
        }
        return saved ? nil : EditFailure(checkedState)
    }

    private func perform(_ change: () throws -> Void) -> EditFailure? {
        checkedEdit { hasAccess in
            let saved = timers.withLock {
                guard timers.canEdit(screenTime: screenTime, at: timers.now, hasEditAccess: hasAccess) else { return false }
                return (try? change()) != nil
            }
            if saved == nil { screenTime.notifyUpdate() }
            return saved == true
        }
    }

    func insert(_ key: Key) -> EditFailure? {
        if key.isGlobal, let keys = try? context.fetch(FetchDescriptor<Key>()),
            !Key.hasUsableGlobalKey(in: keys), !editState().isBlocked
        {
            do {
                try context.saveInSeparateContext { $0.insert(key) }
                return nil
            } catch {
                return .unavailable
            }
        }
        return perform {
            if let draft {
                draft.keys.append(key)
            } else {
                try context.saveInSeparateContext { $0.insert(key) }
            }
        }
    }

    func rename(_ key: Key, to name: String) -> EditFailure? {
        let original = key.name
        return perform {
            key.name = name
            do {
                try key.modelContext?.save()
            } catch {
                key.name = original
                throw error
            }
        }
    }

    func delete(_ keys: [Key]) -> EditFailure? {
        perform {
            if let draft {
                draft.keys.removeAll { key in keys.contains { $0.id == key.id } }
            } else {
                try context.saveInSeparateContext { writer in
                    let ids = Set(keys.map(\.persistentModelID))
                    for key in try writer.fetch(FetchDescriptor<Key>()) where ids.contains(key.persistentModelID) {
                        writer.delete(key)
                    }
                }
            }
        }
    }

    func rename(_ group: AppGroup, to name: String) -> EditFailure? {
        perform {
            group.name = name
            group.lastUpdated = timers.now
        }
    }

    func duplicate(_ schedule: BlockSchedule, among schedules: [BlockSchedule]) -> EditFailure? {
        perform {
            let ordered = schedules.sorted { $0.sortIndex < $1.sortIndex }
            let copy = schedule.duplicate(named: CopyNaming.name(for: schedule.name, existing: schedules.map(\.name)))
            context.insert(copy)
            _ = SortIndexing.insert(copy, after: schedule, in: ordered, sortIndex: \.sortIndex)
        }
    }
}
