import SwiftUI

struct GroupKeyRow: View {
    @EditableKeys private var keys
    @EditAccess private var editState
    @Environment(ScreenTimeService.self) private var screenTimeService
    let key: Key

    @State private var isEditing = false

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
            onDelete: {
                guard !editState.isBlocked else {
                    screenTimeService.notifyUpdate()
                    return
                }
                $keys.delete(key)
            }
        )
        .sheet(isPresented: $isEditing) {
            KeyFormSheet(existing: key)
        }
    }
}
