import Foundation
import WidgetKit

enum WidgetSync {
    @discardableResult
    static func sync(
        groups: [AppGroup],
        keys: [Key],
        settings: Settings?,
        screenTimeService: any ScreenTimeProviding,
        sharedStore: any SharedStoreProviding = SharedStore(),
        widgetStore: WidgetSharedStore = WidgetSharedStore(),
        reloadsTimelines: Bool = true
    ) -> Bool {
        let customDomainsEnabled = settings?.enableCustomDomains ?? false
        let widgetGroups = groups.map {
            WidgetGroupDTO(id: $0.id, name: $0.name, sortIndex: $0.sortIndex, detail: $0.selection.selectedTokenCounts)
        }
        let groupSelections: [WidgetGroupSelectionDTO] = groups.compactMap { group in
            guard let selectionData = try? group.selection.toData() else { return nil }
            return WidgetGroupSelectionDTO(
                id: group.id,
                selectionData: selectionData,
                customDomains: group.customDomains
            )
        }
        let keyTypes = KeyType.selectable(registered: keys.map(\.type)).map(\.rawValue)
        let durations = (settings?.unblockDurations ?? TimedUnblockDuration.presets).map(\.seconds)

        let synced =
            SharedFileLock.withLock(at: sharedStore.lockURL) {
                let blockStatuses = Dictionary(
                    uniqueKeysWithValues: groups.map { group in
                        (
                            group.id.uuidString,
                            screenTimeService.blockStatus(
                                selection: group.selection,
                                customDomains: customDomainsEnabled ? group.customDomains : []
                            ).widget.rawValue
                        )
                    })
                widgetStore.saveGroups(widgetGroups)
                sharedStore.saveWidgetGroupSelections(groupSelections)
                widgetStore.saveKeyTypes(keyTypes)
                widgetStore.saveBlockStatuses(blockStatuses)
                widgetStore.saveUnblockDurations(durations)
                return true
            } ?? false
        if synced && reloadsTimelines {
            reloadTimelines()
        }
        return synced
    }

    static func reloadTimelines() {
        WidgetCenter.shared.reloadAllTimelines()
        if #available(iOS 18.0, *) {
            ControlCenter.shared.reloadAllControls()
        }
    }
}

extension BlockStatus {
    var widget: WidgetBlockStatus {
        switch self {
        case .all: .blocked
        case .some: .partial
        case .none: .unblocked
        }
    }
}
