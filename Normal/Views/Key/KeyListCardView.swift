import SwiftData
import SwiftUI

struct KeyListCardView: View {
    @EditAccess private var editState
    @Environment(ScreenTimeService.self) private var screenTimeService

    @Query private var keys: [Key]

    @State private var unblockAlert: UnblockAlert?
    @State private var showDeleteConfirmation = false
    @State private var showLastKeyAlert = false

    let key: Key
    @Binding var editingKeyID: UUID?

    private var isLastKey: Bool {
        !Key.canDelete(key, in: keys)
    }

    var body: some View {
        GlassCard(spacing: DS.Spacing.lg) {
            HStack(spacing: DS.Spacing.lg) {
                CircleIconAvatar(systemImage: key.symbolName)

                VStack(alignment: .leading, spacing: DS.Spacing.xs - 2) {
                    Text(key.name).font(.headline)
                    Text(key.displayTypeLabel)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.caption2.bold())
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityIdentifier("key.card")
        .onTapGesture { editingKeyID = key.id }
        .editDeleteContextMenu(
            isDisabled: editState.isBlocked,
            onEdit: { editingKeyID = key.id },
            onDelete: attemptDelete
        )
        .deleteConfirmation(
            title: "Delete Key?",
            itemName: key.name,
            isPresented: $showDeleteConfirmation,
            onDelete: {
                guard Key.canDelete(key, in: keys) else { return }
                unblockAlert = $editState.delete([key]).map(UnblockAlert.deleteFailed)
            }
        )
        .unblockAlert($unblockAlert)
        .alert("Can't Delete Key", isPresented: $showLastKeyAlert) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Keep a global key that works on this device. Add another key before deleting this one.")
        }
    }

    private func attemptDelete() {
        guard !editState.isBlocked else {
            screenTimeService.notifyUpdate()
            return
        }
        if isLastKey {
            showLastKeyAlert = true
        } else {
            showDeleteConfirmation = true
        }
    }
}
