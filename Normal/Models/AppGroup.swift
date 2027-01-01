import FamilyControls
import Foundation
import SwiftData

@Model
final class AppGroup: Identifiable {
    @Attribute(.unique) var id: UUID
    var name: String
    var selection: FamilyActivitySelection
    var lastUpdated: Date
    var sortIndex: Int = 0
    var customDomains: [String] = []
    var overridesDefaultDuration: Bool = false
    var defaultUnblockSeconds: Int?
    var overridesDefaultKey: Bool = false
    var defaultKeyType: KeyType?

    init(id: UUID = UUID(), name: String, selection: FamilyActivitySelection, sortIndex: Int = 0, customDomains: [String] = []) {
        self.id = id
        self.name = name
        self.selection = selection
        lastUpdated = .now
        self.sortIndex = sortIndex
        self.customDomains = customDomains
    }

    var durationOverride: DefaultOverride<TimedUnblockDuration> {
        get {
            DefaultOverride(
                isOverridden: overridesDefaultDuration,
                value: defaultUnblockSeconds.flatMap(TimedUnblockDuration.init(validating:))
            )
        }
        set {
            overridesDefaultDuration = newValue != .appDefault
            defaultUnblockSeconds = newValue.storedValue?.seconds
        }
    }

    var keyOverride: DefaultOverride<KeyType> {
        get {
            DefaultOverride(isOverridden: overridesDefaultKey, value: defaultKeyType)
        }
        set {
            overridesDefaultKey = newValue != .appDefault
            defaultKeyType = newValue.storedValue
        }
    }

    func deleteCascading(from context: ModelContext) throws {
        if context.hasChanges { try context.save() }
        let writer = ModelContext(context.container, isAutosaveEnabled: false)
        let groupID = id
        let keys = FetchDescriptor<Key>(predicate: #Predicate { $0.groupID == groupID })
        for key in try writer.fetch(keys) {
            writer.delete(key)
        }
        writer.delete(writer.model(for: persistentModelID))
        try writer.save()
    }
}
