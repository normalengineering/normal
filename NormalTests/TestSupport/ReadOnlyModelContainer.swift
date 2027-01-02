import Foundation
import SwiftData

@testable import Normal

@MainActor
enum ReadOnlyModelContainer {
    static func make(in directory: URL, seed: (ModelContext) -> Void) throws -> ModelContainer {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appending(path: "normal.store")
        let schema = Schema(NormalApp.models)
        func open(allowsSave: Bool) throws -> ModelContainer {
            try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, url: url, allowsSave: allowsSave))
        }
        do {
            let writer = try ModelContext(open(allowsSave: true))
            seed(writer)
            try writer.save()
        }
        return try open(allowsSave: false)
    }
}
