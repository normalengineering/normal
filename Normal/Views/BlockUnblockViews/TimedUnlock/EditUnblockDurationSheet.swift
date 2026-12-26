import SwiftData
import SwiftUI

struct EditUnblockDurationSheet: View {
    @Environment(EditSessionService.self) private var editSessionService
    @Query private var allSettings: [Settings]

    let grant: EditUnblockGrant

    private var settings: Settings {
        allSettings.unwrapped
    }

    var body: some View {
        TimedUnblockSheet(
            title: String(localized: "Unblock Editing"),
            durations: settings.unblockDurations,
            initialDuration: settings.resolvedEditDefaultDuration,
            timedFooter: "Editing will automatically re-block after this time.",
            permanentFooter: "You will need to manually block editing again.",
            onConfirm: { length in
                BlockActions.unblockEditing(for: length, grant: grant, editSessionService: editSessionService)
            }
        )
    }
}
