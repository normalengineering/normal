import SwiftUI

struct GroupKeyRow: View {
    @EditAccess private var editState
    let key: Key
    @Binding var editingKeyID: UUID?

    @State private var showDeleteConfirmation = false
    @State private var unblockAlert: UnblockAlert?

    var body: some View {
        Button {
            editingKeyID = key.id
        } label: {
            HStack {
                Label {
                    VStack(alignment: .leading, spacing: DS.Spacing.xs - 2) {
                        Text(key.name)
                        Text(key.displayTypeLabel)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: key.symbolName)
                }
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .swipeActions {
            if !editState.isBlocked {
                Button("Delete", systemImage: "trash", action: attemptDelete)
                    .tint(.red)
            }
        }
        .editDeleteContextMenu(
            isDisabled: editState.isBlocked,
            onEdit: { editingKeyID = key.id },
            onDelete: attemptDelete
        )
        .deleteConfirmation(
            title: "Delete Key?",
            itemName: key.name,
            isPresented: $showDeleteConfirmation,
            onDelete: delete
        )
        .unblockAlert($unblockAlert)
    }

    private func attemptDelete() {
        if $editState.draft == nil {
            showDeleteConfirmation = true
        } else {
            delete()
        }
    }

    private func delete() {
        unblockAlert = $editState.delete([key]).map(UnblockAlert.deleteFailed)
    }
}
