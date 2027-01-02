import FamilyControls
import Foundation
import ManagedSettings
import SwiftData
import Testing

@testable import Normal

@MainActor
final class WidgetBackgroundSyncTests {
    private let suiteName = "widget-sync-\(UUID().uuidString)"
    private let defaults: UserDefaults
    private let store: SharedStore
    private let widgetStore: WidgetSharedStore

    init() throws {
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        self.defaults = defaults
        store = SharedStore(defaults: defaults)
        widgetStore = WidgetSharedStore(defaults: defaults)
    }

    deinit {
        UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
    }

    @Test func widgetUsesTheAppliedBlockWhenTheStoreRejectsAChange() throws {
        final class UnchangedShields: ShieldApplying {
            func currentShields() -> ShieldPlan { ShieldPlan() }
            func apply(_ plan: ShieldPlan) {}
            func replaceHiddenApplications(_ tokens: Set<ApplicationToken>) {}
        }

        let id = UUID()
        let selection = TokenFixtures.selection(apps: [1])
        let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
        store.saveWidgetGroupSelections([
            WidgetGroupSelectionDTO(id: id, selectionData: try selection.toData(), customDomains: [])
        ])
        ShieldReconciler.reconcile(sharedStore: store, shields: UnchangedShields(), monitoredActivities: [], at: now) {
            $0.block(selection, customDomains: [], at: now)
        }
        #expect(widgetStore.groupState(forGroupId: id, now: now) == .unblocked(until: nil))
    }

    @Test func reconcileUpdatesWidgetBlockStatusWhenGroupTimerExpires() throws {
        let shields = InMemoryShieldStore(startBlocked: false)
        let groupID = UUID()
        let selection = TokenFixtures.selection(apps: [1])
        let base = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let endDate = base.addingTimeInterval(900)

        var manual = ManualBlockState()
        manual.blockAll(selection, customDomains: [], at: base.addingTimeInterval(-3600))
        store.saveManualBlockState(manual)
        store.saveTimedUnblocks([
            try TimedUnblockDTO(
                id: groupID.uuidString,
                selectionData: selection.toData(),
                endDate: endDate,
                activityName: SharedConstants.groupTimedUnblockActivityName(for: groupID),
                isGroupUnblock: true,
                startDate: base
            )
        ])
        store.saveWidgetBlockStatuses([groupID.uuidString: .blocked])

        let during = base.addingTimeInterval(60)
        ShieldReconciler.reconcile(sharedStore: store, shields: shields, monitoredActivities: [], at: during)
        #expect(widgetStore.groupState(forGroupId: groupID, now: during) == .unblocked(until: endDate))

        let expiryNow = endDate.addingTimeInterval(5)
        let plan = ShieldReconciler.reconcile(
            sharedStore: store,
            shields: shields,
            monitoredActivities: [],
            at: expiryNow
        )

        #expect(plan != nil)
        #expect(store.loadTimedUnblocks().isEmpty)
        #expect(shields.currentShields().applications == selection.applicationTokens)
        #expect(widgetStore.blockStatus(forGroupId: groupID) == .blocked)
        #expect(widgetStore.groupState(forGroupId: groupID, now: expiryNow) == .blocked)
    }

    @Test func widgetStopsCountingDownWhenManualBlocksCoverTheEntireGroup() throws {
        let shields = InMemoryShieldStore(startBlocked: false)
        let id = UUID()
        let selection = TokenFixtures.selection(apps: [1, 2])
        let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let end = start.addingTimeInterval(1800)
        store.saveWidgetGroupSelections([
            WidgetGroupSelectionDTO(id: id, selectionData: try selection.toData(), customDomains: [])
        ])
        store.saveTimedUnblocks([
            try TimedUnblockDTO(
                id: id.uuidString,
                selectionData: TokenFixtures.selection(apps: [1]).toData(),
                endDate: end,
                activityName: SharedConstants.groupTimedUnblockActivityName(for: id),
                isGroupUnblock: true,
                startDate: start
            )
        ])

        let first = start.addingTimeInterval(600)
        ShieldReconciler.reconcile(sharedStore: store, shields: shields, monitoredActivities: [], at: first) {
            $0.block(TokenFixtures.selection(apps: [1]), customDomains: [], at: first)
        }
        #expect(widgetStore.groupState(forGroupId: id, now: first) == .unblocked(until: end))

        let second = start.addingTimeInterval(900)
        ShieldReconciler.reconcile(sharedStore: store, shields: shields, monitoredActivities: [], at: second) {
            $0.block(TokenFixtures.selection(apps: [2]), customDomains: [], at: second)
        }
        #expect(widgetStore.timedUnblockEnd(forGroupId: id) == end)
        #expect(widgetStore.groupState(forGroupId: id, now: second) == .blocked)
    }

    @Test func reconcileUpdatesWidgetBlockStatusWhenActiveScheduleMaintainsUnblock() throws {
        let shields = InMemoryShieldStore(startBlocked: false)
        let groupID = UUID()
        let selection = TokenFixtures.selection(apps: [1])
        let calendar = Calendar.current
        let dayStart = calendar.startOfDay(for: Date(timeIntervalSinceReferenceDate: 800_000_000))
        let start = try #require(calendar.date(bySettingHour: 9, minute: 0, second: 0, of: dayStart))
        let expiry = try #require(calendar.date(bySettingHour: 9, minute: 30, second: 0, of: dayStart))
        let weekday = calendar.component(.weekday, from: start)

        var manual = ManualBlockState()
        manual.blockAll(selection, customDomains: [], at: start.addingTimeInterval(-3600))
        store.saveManualBlockState(manual)

        let scheduleID = UUID()
        store.saveSchedules([
            try ScheduleDTO(
                id: scheduleID,
                name: "Morning Unblock",
                selectionData: selection.toData(),
                startHour: 9,
                startMinute: 0,
                durationMinutes: 120,
                weekdays: [weekday],
                shouldBlock: false,
                isTimed: true,
                customDomains: [],
                isEnabled: true,
                activatedAt: start.addingTimeInterval(-3600)
            )
        ])
        store.saveTimedUnblocks([
            try TimedUnblockDTO(
                id: groupID.uuidString,
                selectionData: selection.toData(),
                endDate: expiry,
                activityName: SharedConstants.groupTimedUnblockActivityName(for: groupID),
                isGroupUnblock: true,
                startDate: start.addingTimeInterval(60)
            )
        ])
        store.saveWidgetBlockStatuses([groupID.uuidString: .blocked])

        let plan = ShieldReconciler.reconcile(
            sharedStore: store,
            shields: shields,
            monitoredActivities: [SharedConstants.scheduleActivityName(for: scheduleID)],
            at: expiry.addingTimeInterval(5)
        )

        #expect(plan != nil)
        #expect(store.loadTimedUnblocks().isEmpty)
        #expect(shields.currentShields().applications.isEmpty)
        #expect(widgetStore.blockStatus(forGroupId: groupID) == .unblocked)
        #expect(
            widgetStore.groupState(forGroupId: groupID, now: expiry.addingTimeInterval(5)) == .unblocked(until: nil)
        )

        let scheduleEnd = try #require(calendar.date(bySettingHour: 11, minute: 0, second: 0, of: dayStart))
        ShieldReconciler.reconcile(
            sharedStore: store,
            shields: shields,
            monitoredActivities: [SharedConstants.scheduleActivityName(for: scheduleID)],
            at: scheduleEnd
        )
        #expect(widgetStore.groupState(forGroupId: groupID, now: scheduleEnd) == .blocked)
    }

    @Test func reconcileUpdatesWidgetBlockStatusesWhenScheduleStartsAndEnds() throws {
        let shields = InMemoryShieldStore(startBlocked: false)
        let groupID = UUID()
        let selection = TokenFixtures.selection(apps: [1])
        let calendar = Calendar.current
        let dayStart = calendar.startOfDay(for: Date(timeIntervalSinceReferenceDate: 800_000_000))
        let start = try #require(calendar.date(bySettingHour: 9, minute: 0, second: 0, of: dayStart))
        let end = try #require(calendar.date(bySettingHour: 11, minute: 0, second: 0, of: dayStart))
        let weekday = calendar.component(.weekday, from: start)

        let scheduleID = UUID()
        store.saveSchedules([
            try ScheduleDTO(
                id: scheduleID,
                name: "Work",
                selectionData: selection.toData(),
                startHour: 9,
                startMinute: 0,
                durationMinutes: 120,
                weekdays: [weekday],
                shouldBlock: true,
                isTimed: true,
                customDomains: [],
                isEnabled: true,
                activatedAt: start.addingTimeInterval(-3600)
            )
        ])
        store.saveWidgetGroupSelections([
            WidgetGroupSelectionDTO(id: groupID, selectionData: try selection.toData(), customDomains: [])
        ])
        store.saveWidgetBlockStatuses([groupID.uuidString: .unblocked])

        let activities: Set<String> = [SharedConstants.scheduleActivityName(for: scheduleID)]
        let duringPlan = ShieldReconciler.reconcile(
            sharedStore: store,
            shields: shields,
            monitoredActivities: activities,
            at: start.addingTimeInterval(60)
        )
        #expect(duringPlan != nil)
        #expect(widgetStore.blockStatus(forGroupId: groupID) == .blocked)

        let afterPlan = ShieldReconciler.reconcile(
            sharedStore: store,
            shields: shields,
            monitoredActivities: activities,
            at: end.addingTimeInterval(60)
        )
        #expect(afterPlan != nil)
        #expect(widgetStore.blockStatus(forGroupId: groupID) == .unblocked)
    }

    @Test func reconcileUpdatesCachedGroupStatusesIndependentlyWhenMainTimerExpires() throws {
        let shields = InMemoryShieldStore(startBlocked: false)
        let mainSelection = TokenFixtures.selection(apps: [1, 2])
        let groupA = UUID()
        let groupB = UUID()
        let groupC = UUID()
        let groupD = UUID()
        let base = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let mainEnd = base.addingTimeInterval(900)
        let activeGroupEnd = base.addingTimeInterval(1800)

        var manual = ManualBlockState()
        manual.blockAll(mainSelection, customDomains: [], at: base.addingTimeInterval(-3600))
        store.saveManualBlockState(manual)
        store.saveWidgetGroupSelections([
            WidgetGroupSelectionDTO(
                id: groupA,
                selectionData: try TokenFixtures.selection(apps: [1]).toData(),
                customDomains: []
            ),
            WidgetGroupSelectionDTO(
                id: groupB,
                selectionData: try TokenFixtures.selection(apps: [2]).toData(),
                customDomains: []
            ),
            WidgetGroupSelectionDTO(
                id: groupC,
                selectionData: try TokenFixtures.selection(apps: [3]).toData(),
                customDomains: []
            ),
            WidgetGroupSelectionDTO(
                id: groupD,
                selectionData: try TokenFixtures.selection(apps: [1, 3]).toData(),
                customDomains: []
            ),
        ])
        store.saveTimedUnblocks([
            try TimedUnblockDTO(
                id: TimedUnblockService.mainID,
                selectionData: mainSelection.toData(),
                endDate: mainEnd,
                activityName: SharedConstants.mainTimedUnblockActivityName,
                isGroupUnblock: false,
                startDate: base
            ),
            try TimedUnblockDTO(
                id: groupB.uuidString,
                selectionData: TokenFixtures.selection(apps: [2]).toData(),
                endDate: activeGroupEnd,
                activityName: SharedConstants.groupTimedUnblockActivityName(for: groupB),
                isGroupUnblock: true,
                startDate: base
            ),
        ])
        store.saveWidgetBlockStatuses([
            groupA.uuidString: .unblocked,
            groupB.uuidString: .unblocked,
            groupC.uuidString: .unblocked,
            groupD.uuidString: .unblocked,
        ])

        let afterMainExpiry = mainEnd.addingTimeInterval(5)
        let firstPlan = ShieldReconciler.reconcile(
            sharedStore: store,
            shields: shields,
            monitoredActivities: [],
            at: afterMainExpiry
        )
        #expect(firstPlan != nil)
        #expect(widgetStore.blockStatus(forGroupId: groupA) == .blocked)
        #expect(widgetStore.groupState(forGroupId: groupA, now: afterMainExpiry) == .blocked)
        #expect(widgetStore.groupState(forGroupId: groupB, now: afterMainExpiry) == .unblocked(until: activeGroupEnd))
        #expect(widgetStore.blockStatus(forGroupId: groupC) == .unblocked)
        #expect(widgetStore.groupState(forGroupId: groupC, now: afterMainExpiry) == .unblocked(until: nil))
        #expect(widgetStore.blockStatus(forGroupId: groupD) == .partial)
        #expect(widgetStore.groupState(forGroupId: groupD, now: afterMainExpiry) == .blocked)

        let afterAllExpiry = activeGroupEnd.addingTimeInterval(5)
        let secondPlan = ShieldReconciler.reconcile(
            sharedStore: store,
            shields: shields,
            monitoredActivities: [],
            at: afterAllExpiry
        )
        #expect(secondPlan != nil)
        #expect(widgetStore.blockStatus(forGroupId: groupA) == .blocked)
        #expect(widgetStore.blockStatus(forGroupId: groupB) == .blocked)
        #expect(widgetStore.groupState(forGroupId: groupB, now: afterAllExpiry) == .blocked)
        #expect(widgetStore.blockStatus(forGroupId: groupC) == .unblocked)
    }

    @Test func widgetSyncSavesGroupSelectionsAndStatuses() throws {
        let screenTime = FakeScreenTimeService()
        screenTime.stubBlockStatus = .all
        let settings = Settings()
        settings.enableCustomDomains = true
        let group = AppGroup(name: "Social", selection: TokenFixtures.selection(apps: [1]), customDomains: ["x.com"])

        #expect(
            WidgetSync.sync(
                groups: [group],
                keys: [],
                settings: settings,
                screenTimeService: screenTime,
                sharedStore: store,
                widgetStore: widgetStore
            )
        )

        #expect(widgetStore.blockStatus(forGroupId: group.id) == .blocked)

        store.setCustomDomainsEnabled(true)
        let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
        ShieldReconciler.reconcile(
            sharedStore: store, shields: InMemoryShieldStore(startBlocked: false), monitoredActivities: [], at: now
        ) {
            $0.block(TokenFixtures.selection(apps: [1]), customDomains: [], at: now)
        }
        #expect(widgetStore.blockStatus(forGroupId: group.id) == .partial)
    }

    @Test func widgetSyncKeepsGroupCustomDomainsWhenCustomDomainsToggleIsOff() throws {
        let screenTime = FakeScreenTimeService()
        screenTime.stubBlockStatus = .none
        let settings = Settings()
        settings.enableCustomDomains = false
        let domainOnlyGroup = AppGroup(name: "Web", selection: FamilyActivitySelection(), customDomains: ["x.com"])

        #expect(
            WidgetSync.sync(
                groups: [domainOnlyGroup],
                keys: [],
                settings: settings,
                screenTimeService: screenTime,
                sharedStore: store,
                widgetStore: widgetStore
            )
        )

        #expect(store.loadWidgetGroupSelections().first?.customDomains == ["x.com"])
    }

    @Test func reconcileAppliesCustomDomainsToggleToCachedGroupStatuses() throws {
        let groupID = UUID()
        let base = Date(timeIntervalSinceReferenceDate: 800_000_000)

        store.saveWidgetGroupSelections([
            WidgetGroupSelectionDTO(
                id: groupID,
                selectionData: try TokenFixtures.selection(apps: [1]).toData(),
                customDomains: ["x.com"]
            )
        ])
        var manual = ManualBlockState()
        manual.blockAll(TokenFixtures.selection(apps: [1]), customDomains: [], at: base.addingTimeInterval(-3600))
        store.saveManualBlockState(manual)

        store.setCustomDomainsEnabled(false)
        ShieldReconciler.reconcile(
            sharedStore: store,
            shields: InMemoryShieldStore(startBlocked: false),
            monitoredActivities: [],
            at: base
        )
        #expect(widgetStore.blockStatus(forGroupId: groupID) == .blocked)

        store.setCustomDomainsEnabled(true)
        ShieldReconciler.reconcile(
            sharedStore: store,
            shields: InMemoryShieldStore(startBlocked: false),
            monitoredActivities: [],
            at: base
        )
        #expect(widgetStore.blockStatus(forGroupId: groupID) == .partial)
    }

    @Test func widgetSyncSkipsWritesWhenLockIsUnavailable() throws {
        let missingLock = FileManager.default.temporaryDirectory
            .appending(path: "missing-\(UUID().uuidString)")
            .appending(path: "shields.lock")
        let store = SharedStore(defaults: defaults, lockURL: missingLock)
        let group = AppGroup(name: "Social", selection: TokenFixtures.selection(apps: [1]), customDomains: ["x.com"])
        store.saveWidgetBlockStatuses([group.id.uuidString: .blocked])

        let screenTime = FakeScreenTimeService()
        screenTime.stubBlockStatus = .none

        #expect(
            !WidgetSync.sync(
                groups: [group],
                keys: [],
                settings: Settings(),
                screenTimeService: screenTime,
                sharedStore: store,
                widgetStore: widgetStore
            )
        )
        #expect(widgetStore.blockStatus(forGroupId: group.id) == .blocked)
        #expect(store.loadWidgetGroupSelections().isEmpty)
    }

    @Test func failedIntentGroupReadPreservesWidgetState() throws {
        let id = UUID()
        widgetStore.saveGroups([WidgetGroupDTO(id: id, name: "Work", sortIndex: 0)])
        store.saveWidgetBlockStatuses([id.uuidString: .unblocked])
        let intents = IntentContext(
            container: try InMemoryModelContainer.make(),
            screenTimeService: FakeScreenTimeService(),
            timedUnblockService: TimedUnblockService(activityCenter: FakeDeviceActivityCenter(), sharedStore: store, onExpirationAt: { _ in true })
        )
        var statusOnReload: WidgetBlockStatus?
        let synced = intents.syncExternalSurfaces(
            settings: Settings(),
            widgetStore: widgetStore,
            fetchGroups: { _ in throw CocoaError(.fileReadUnknown) },
            reloadTimelines: { statusOnReload = widgetStore.blockStatus(forGroupId: id) }
        )
        #expect(!synced)
        #expect(widgetStore.group(id: id)?.name == "Work")
        #expect(statusOnReload == .unblocked)
    }

    private func restoreGroupBreakAfterUpgrade(_ group: AppGroup, at now: Date) throws -> (ScreenTimeService, TimedUnblockService) {
        var manual = ManualBlockState()
        manual.blockAll(group.selection, customDomains: [], at: now.addingTimeInterval(-3600))
        store.saveManualBlockState(manual)
        store.saveTimedUnblocks([
            try TimedUnblockDTO(
                id: group.id.uuidString,
                selectionData: group.selection.toData(),
                endDate: now.addingTimeInterval(1800),
                activityName: SharedConstants.groupTimedUnblockActivityName(for: group.id),
                isGroupUnblock: true,
                startDate: now.addingTimeInterval(-60)
            )
        ])
        store.saveWidgetBlockStatuses([group.id.uuidString: .unblocked])

        let activity = FakeDeviceActivityCenter()
        let screenTime = ScreenTimeService(
            defaults: defaults,
            shield: InMemoryShieldStore(startBlocked: false),
            sharedStore: store,
            activityCenter: activity,
            clock: { now }
        )
        let timers = TimedUnblockService(activityCenter: activity, sharedStore: store, clock: { now }, onExpirationAt: { _ in true })
        return (screenTime, timers)
    }

    @Test func widgetReblocksAfterUnblockAllReplacesAGroupBreak() throws {
        let group = AppGroup(name: "Social", selection: TokenFixtures.selection(apps: [1]))
        let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let (screenTime, timers) = try restoreGroupBreakAfterUpgrade(group, at: now)
        defer { timers.clearAll() }

        try timers.startMain(duration: .fifteenMinutes, selection: group.selection, screenTimeService: screenTime)
        let end = now.addingTimeInterval(900)
        try #require(screenTime.reconcile(at: end))
        #expect(widgetStore.blockStatus(forGroupId: group.id) == .blocked)
    }

    @Test(arguments: [true, false])
    func blockShortcutShowsBlockedAfterUpgradeWhenWidgetSyncFails(blockAll: Bool) throws {
        let container = try InMemoryModelContainer.make()
        let selection = TokenFixtures.selection(apps: [1])
        let group = AppGroup(name: "Social", selection: selection)
        let settings = Settings()
        let main = SelectedApps(selection: selection)
        container.mainContext.insert(main)
        container.mainContext.insert(group)
        container.mainContext.insert(settings)
        try container.mainContext.save()

        let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let (screenTime, timers) = try restoreGroupBreakAfterUpgrade(group, at: now)
        if blockAll {
            try #require(BlockActions.blockAll(mainSelection: main, settings: settings, screenTimeService: screenTime, timedUnblockService: timers))
        } else {
            try BlockActions.blockGroup(
                group,
                in: SelectionConstraint(main: main, customDomainsEnabled: settings.enableCustomDomains),
                screenTimeService: screenTime,
                timedUnblockService: timers
            )
        }
        #expect(screenTime.blockStatus(selection: selection) == .all)
        #expect(widgetStore.blockStatus(forGroupId: group.id) == .blocked)

        let missingLock = FileManager.default.temporaryDirectory
            .appending(path: "missing-\(UUID().uuidString)")
            .appending(path: "shields.lock")
        let lockedStore = SharedStore(defaults: defaults, lockURL: missingLock)
        let timedUnblock = TimedUnblockService(
            activityCenter: FakeDeviceActivityCenter(),
            sharedStore: lockedStore,
            clock: { now },
            onExpirationAt: { _ in true }
        )
        let intents = IntentContext(
            container: container,
            screenTimeService: screenTime,
            timedUnblockService: timedUnblock
        )

        var statusOnReload: WidgetGroupState?
        let synced = intents.syncExternalSurfaces(
            settings: settings,
            widgetStore: widgetStore,
            reloadTimelines: { statusOnReload = widgetStore.groupState(forGroupId: group.id, now: now) }
        )

        #expect(!synced)
        #expect(statusOnReload == .blocked)
    }
}
