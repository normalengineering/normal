import Foundation

nonisolated struct PendingUnblockStart: Codable {
    enum State: String, Codable {
        case waiting, started
    }

    let id: UUID
    var state: State = .waiting

    private static func url(in store: some SharedStoreProviding) throws -> URL {
        guard let lock = store.lockURL else { throw CocoaError(.fileNoSuchFile) }
        return lock.deletingLastPathComponent().appending(path: "pending-unblock-start.plist")
    }

    func save(in store: some SharedStoreProviding) throws {
        let data = try PropertyListEncoder().encode(self)
        try data.write(to: Self.url(in: store), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private static func read(_ id: UUID, in store: some SharedStoreProviding) throws -> Self? {
        let url = try url(in: store)
        do {
            let record = try PropertyListDecoder().decode(Self.self, from: Data(contentsOf: url))
            return record.id == id ? record : nil
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        } catch is DecodingError {
            return nil
        }
    }

    static func observe(_ schedule: ScheduleDTO, at date: Date, in store: some SharedStoreProviding) throws -> State? {
        guard let id = schedule.pendingUnblockID, var record = try read(id, in: store) else { return nil }
        if record.state == .waiting, schedule.hasStartedTimedUnblock(at: date) {
            record.state = .started
            try record.save(in: store)
        }
        return record.state
    }

    static func remove(_ id: UUID, in store: some SharedStoreProviding) {
        guard (try? read(id, in: store)) != nil else { return }
        try? FileManager.default.removeItem(at: url(in: store))
    }
}
