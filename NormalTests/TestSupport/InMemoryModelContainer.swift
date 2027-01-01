import Foundation
import SwiftData

@testable import Normal

@MainActor
enum InMemoryModelContainer {
    static func make(storing models: any PersistentModel...) throws -> ModelContainer {
        let schema = Schema(NormalApp.models)
        let container = try ModelContainer(
            for: schema,
            configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        )
        container.mainContext.autosaveEnabled = false
        for model in models {
            container.mainContext.insert(model)
        }
        if !models.isEmpty { try container.mainContext.save() }
        return container
    }
}
