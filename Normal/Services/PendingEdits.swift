import Foundation
import ManagedSettings
import SwiftData

struct PendingEdits {
    let container: ModelContainer
    let directory: URL

    var schedule: EditFile<ScheduleEdit> {
        EditFile(url: directory.appending(path: "pending-schedule.plist"))
    }

    var group: EditFile<GroupEdit> {
        EditFile(url: directory.appending(path: "pending-group.plist"))
    }

    func recoverGroup(
        in store: any SharedStoreProviding, screenTime: any ScreenTimeProviding, at now: Date,
        cancel: (UUID) -> Void
    ) throws {
        guard let edit = try group.read() else { return }
        guard let matches = try? edit.matchesSavedGroup(in: container) else {
            throw ScheduleRegistrationError.storageUnavailable
        }
        if matches {
            edit.apply(to: store, at: now, cancel: cancel)
            guard screenTime.reconcile(at: now) else { throw ScheduleRegistrationError.storageUnavailable }
        }
        group.clear()
    }

    var selection: EditFile<SelectionEdit> {
        EditFile(url: directory.appending(path: "pending-selection.plist"))
    }

    struct EditFile<Value: Codable> {
        let url: URL

        func stage(_ value: Value) throws {
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                let data = try PropertyListEncoder().encode(value)
                try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            } catch {
                throw ScheduleRegistrationError.storageUnavailable
            }
        }

        func read() throws -> Value? {
            do {
                return try PropertyListDecoder().decode(Value.self, from: Data(contentsOf: url))
            } catch CocoaError.fileReadNoSuchFile {
                return nil
            } catch is DecodingError {
                clear()
                return nil
            } catch {
                throw ScheduleRegistrationError.storageUnavailable
            }
        }

        func clear() {
            try? FileManager.default.removeItem(at: url)
        }
    }

    struct ScheduleEdit: Codable {
        let id: UUID
        let target: ScheduleDTO?
        private let applications: [ApplicationToken: ManualEntry]?
        private let categories: [ActivityCategoryToken: ManualEntry]?
        private let webDomains: [WebDomainToken: ManualEntry]?
        private let customDomains: [String: ManualEntry]?

        init(id: UUID, target: ScheduleDTO? = nil, manual: ManualBlockState?) throws {
            guard let manual else { throw ScheduleRegistrationError.storageUnavailable }
            self.id = id
            self.target = target
            applications = manual.applications.scheduleEntries[id]
            categories = manual.categories.scheduleEntries[id]
            webDomains = manual.webDomains.scheduleEntries[id]
            customDomains = manual.customDomains.scheduleEntries[id]
        }

        func restore(into manual: inout ManualBlockState) {
            func restore<Token>(_ entries: [Token: ManualEntry]?, into layer: inout ManualLayer<Token>) {
                guard let entries else { return }
                for (token, entry) in entries where entry.scheduleID == id && entry.supersedes(layer.entry(for: token)) {
                    layer.setScheduleIfNewer(entry, for: [token])
                }
            }
            restore(applications, into: &manual.applications)
            restore(categories, into: &manual.categories)
            restore(webDomains, into: &manual.webDomains)
            restore(customDomains, into: &manual.customDomains)
            if target == nil { manual.retireSchedule(id) }
        }
    }

    func recoverSchedule(in store: any SharedStoreProviding, screenTime: any ScreenTimeProviding) throws -> Bool {
        guard let edit = try schedule.read() else { return false }
        let reader = ModelContext(container)
        let id = edit.id
        let query = FetchDescriptor<BlockSchedule>(predicate: #Predicate { $0.id == id })
        let current: BlockSchedule?
        let main: SelectionConstraint
        do {
            current = try reader.fetch(query).first
            main = try SelectionConstraint(in: reader)
        } catch {
            throw ScheduleRegistrationError.storageUnavailable
        }
        var schedules = store.loadSchedules()
        if let target = edit.target {
            guard let current, current.isEnabled == target.isEnabled, current.hasSameRules(as: target), !main.needsSync(current) else {
                schedule.clear()
                return false
            }
            if let published = schedules.first(where: { $0.id == id }), published.isEnabled == target.isEnabled,
                published.activatedAt == target.activatedAt, published.startsAfter == target.startsAfter, current.hasSameRules(as: published)
            {
                schedule.clear()
                return false
            }
        } else if current != nil {
            schedule.clear()
            return false
        }

        if store.loadManualBlockState() == nil, !screenTime.reconcile() { throw ScheduleRegistrationError.storageUnavailable }
        guard var manual = store.loadManualBlockState() else { throw ScheduleRegistrationError.storageUnavailable }
        edit.restore(into: &manual)
        store.saveManualBlockState(manual)
        schedules.removeAll { $0.id == id }
        if let target = edit.target { schedules.append(target) }
        store.saveSchedules(schedules)
        schedule.clear()
        return true
    }
}

extension SharedStoreProviding {
    func preserving(_ schedule: ScheduleDTO, at date: Date) throws -> ManualBlockState {
        guard var manual = loadManualBlockState() else { throw ScheduleRegistrationError.storageUnavailable }
        ShieldResolver.materializeSchedule(schedule, into: &manual, at: date)
        return manual
    }
}
