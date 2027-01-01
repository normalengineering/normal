import SwiftData

extension ModelContext {
    convenience init(_ container: ModelContainer, isAutosaveEnabled: Bool) {
        self.init(container)
        autosaveEnabled = isAutosaveEnabled
    }
}
