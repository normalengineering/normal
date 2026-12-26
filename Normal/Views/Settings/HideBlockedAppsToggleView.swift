import SwiftUI

struct HideBlockedAppsToggleView: View {
    @Environment(ScreenTimeService.self) private var screenTimeService
    @State private var unblockAlert: UnblockAlert?

    var body: some View {
        Toggle(
            "Hide Blocked Apps",
            isOn: Binding(
                get: { screenTimeService.isHidingBlockedApps },
                set: {
                    if !screenTimeService.setHidingBlockedApps($0) {
                        unblockAlert = .updateFailed
                    }
                }
            )
        )
        .accessibilityIdentifier("settings.hideBlockedAppsToggle")
        .unblockAlert($unblockAlert)
    }
}
