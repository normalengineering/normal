import SwiftUI

struct GroupKeyRow: View {
    @EditAccess private var editState
    let key: Key
    @Binding var editingKeyID: UUID?

    @State private var keyUpdateFailed = false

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
        .editDeleteContextMenu(
            isDisabled: editState.isBlocked,
            onEdit: { editingKeyID = key.id },
            onDelete: { keyUpdateFailed = !$editState.delete([key]) }
        )
        .keyUpdateAlert($keyUpdateFailed)
    }
}
