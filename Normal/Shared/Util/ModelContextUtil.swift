import SwiftData

extension ModelContext {
    convenience init(_ container: ModelContainer, isAutosaveEnabled: Bool) {
        self.init(container)
        autosaveEnabled = isAutosaveEnabled
    }

    func saveInSeparateContext(_ change: (ModelContext) throws -> Void) throws {
        if hasChanges { try save() }
        let writer = ModelContext(container, isAutosaveEnabled: false)
        try change(writer)
        try writer.save()
    }
}
