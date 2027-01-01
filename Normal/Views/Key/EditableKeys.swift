import SwiftData
import SwiftUI

@Observable
final class DraftKeys {
    var keys: [Key] = []
}

@propertyWrapper
struct EditableKeys: DynamicProperty {
    @Environment(\.modelContext) private var modelContext
    @Environment(DraftKeys.self) private var draft: DraftKeys?
    @Query private var stored: [Key]

    var wrappedValue: [Key] {
        stored + (draft?.keys ?? [])
    }

    var projectedValue: Self { self }

    func insert(_ key: Key) {
        if let draft {
            draft.keys.append(key)
        } else {
            modelContext.insert(key)
        }
    }

    func delete(_ key: Key) {
        if let draft {
            draft.keys.removeAll { $0.id == key.id }
        } else {
            modelContext.delete(key)
        }
    }
}
