import SwiftUI

struct GroupKeyRow: View {
    @EditAccess private var editState
    let key: Key

    @State private var isEditing = false
    @State private var keySaveFailed = false

    var body: some View {
        Button {
            isEditing = true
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
        .editDeleteContextMenu(
            isDisabled: editState.isBlocked,
            onEdit: { isEditing = true },
            onDelete: { keySaveFailed = !$editState.delete([key]) }
        )
        .keySaveAlert($keySaveFailed)
        .sheet(isPresented: $isEditing) {
            KeyFormSheet(existing: key)
        }
    }
}
