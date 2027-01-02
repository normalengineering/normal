import Foundation
import SQLite3
import SwiftData
import Testing

@testable import Normal

@MainActor
struct RejectingModelContainer {
    enum Operation: String {
        case insert = "INSERT"
        case update = "UPDATE"
        case delete = "DELETE"
    }

    let container: ModelContainer
    private let url: URL

    init(in directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        url = directory.appending(path: "normal.store")
        let schema = Schema(NormalApp.models)
        container = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, url: url))
    }

    func reject(_ operation: Operation, on table: String) throws {
        try run("CREATE TRIGGER reject BEFORE \(operation.rawValue) ON \(table) BEGIN SELECT abs(-9223372036854775808); END")
    }

    func stopRejecting() throws {
        try run("DROP TRIGGER reject")
    }

    func waitForAutosave() async throws {
        let context = ModelContext(container, isAutosaveEnabled: true)
        context.insert(Settings())
        while context.hasChanges { try await Task.sleep(for: .milliseconds(100)) }
    }

    private func run(_ statement: String) throws {
        var database: OpaquePointer?
        defer { sqlite3_close(database) }
        try #require(sqlite3_open(url.path(percentEncoded: false), &database) == SQLITE_OK)
        try #require(sqlite3_exec(database, statement, nil, nil, nil) == SQLITE_OK)
    }
}
