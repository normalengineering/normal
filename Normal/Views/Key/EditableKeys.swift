import SwiftData
import SwiftUI

@Observable
final class DraftKeys {
    var keys: [Key] = []
}

@propertyWrapper
struct EditableKeys: DynamicProperty {
    @Environment(DraftKeys.self) private var draft: DraftKeys?
    @Query private var stored: [Key]

    var wrappedValue: [Key] {
        stored + (draft?.keys ?? [])
    }
}
