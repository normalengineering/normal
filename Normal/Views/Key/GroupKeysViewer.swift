import SwiftData
import SwiftUI

struct GroupKeysViewer: View {
    @EditAccess private var editState
    @State private var unblockAlert: UnblockAlert?

    @Query(filter: #Predicate<Key> { $0.groupID != nil }, sort: [SortDescriptor(\Key.sortIndex)])
    private var groupKeys: [Key]
    @Query(sort: [SortDescriptor(\AppGroup.sortIndex)])
    private var groups: [AppGroup]
    @State private var editingKeyID: UUID?

    private var sections: [(group: AppGroup, keys: [Key])] {
        groups.compactMap { group in
            let keys = groupKeys.filter { $0.groupID == group.id }
            return keys.isEmpty ? nil : (group, keys)
        }
    }

    var body: some View {
        List {
            ForEach(sections, id: \.group.id) { section in
                Section(section.group.name) {
                    ForEach(section.keys) { key in
                        GroupKeyRow(key: key, editingKeyID: $editingKeyID)
                    }
                    .onDelete(perform: editState.isBlocked ? nil : { offsets in delete(offsets, in: section.keys) })
                }
            }
        }
        .unblockAlert($unblockAlert)
        .editSheet(for: $editingKeyID, in: groupKeys) { key in
            KeyFormSheet(existing: key)
        }
        .navigationTitle("Group Keys")
        .navigationBarTitleDisplayMode(.inline)
        .editProtectionBar(editState, unblockAllMessage: BlockedMessage.deleteKeys)
        .overlay {
            if sections.isEmpty {
                ContentUnavailableView(
                    "No Group Keys",
                    systemImage: "person.2.slash",
                    description: Text("Add group-only keys from a group's edit screen.")
                )
            }
        }
    }

    private func delete(_ offsets: IndexSet, in keys: [Key]) {
        unblockAlert = $editState.delete(offsets.map { keys[$0] }).map(UnblockAlert.deleteFailed)
    }
}
