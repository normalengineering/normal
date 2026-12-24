import DeviceActivity
import FamilyControls
import Foundation
import ManagedSettings
import Testing

@testable import Normal

@MainActor
final class BlockingHarness {
    final class Clock {
        var now: Date

        init(_ now: Date) {
            self.now = now
        }
    }

    let day: Date
    let clock: Clock
    let store = FakeSharedStore()
    let activity = FakeDeviceActivityCenter()
    let shields: InMemoryShieldStore
    let screenTime: ScreenTimeService
    let scheduleService: ScheduleService
    let timedUnblock: TimedUnblockService
    let usageLimits: UsageLimitService
    let settings = Settings()
    let main: SelectedApps
    let constrainSchedules: Bool
    private(set) var schedules: [BlockSchedule] = []

    init(
        mainApps: [UInt8] = [1, 2, 3],
        customDomains: [String] = [],
        startingAt hour: Int = 8,
        constrainSchedules: Bool = true
    ) {
        self.constrainSchedules = constrainSchedules
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: .now)!
        day = Calendar.current.startOfDay(for: tomorrow)
        let clock = Clock(Calendar.current.date(bySettingHour: hour, minute: 0, second: 0, of: day)!)
        self.clock = clock
        shields = InMemoryShieldStore(startBlocked: false)
        let screenTime = ScreenTimeService(
            defaults: UserDefaults(suiteName: "harness-\(UUID().uuidString)")!,
            shield: shields,
            sharedStore: store,
            activityCenter: activity,
            clock: { clock.now }
        )
        self.screenTime = screenTime
        scheduleService = ScheduleService(activityCenter: activity, sharedStore: store, clock: { clock.now })
        timedUnblock = TimedUnblockService(
            activityCenter: activity,
            sharedStore: store,
            clock: { clock.now },
            onExpirationAt: { screenTime.reconcile(at: $0) }
        )
        usageLimits = UsageLimitService(
            activityCenter: activity,
            sharedStore: store,
            ledger: InMemoryUsageLimitLedger(),
            limitShield: InMemoryDailyLimitShield()
        )
        main = SelectedApps(selection: TokenFixtures.selection(apps: mainApps), customDomains: customDomains)
        settings.blockAllPreventsAppDelete = false
        if !customDomains.isEmpty {
            settings.enableCustomDomains = true
            store.setCustomDomainsEnabled(true)
        }
    }

    func at(_ hour: Int, _ minute: Int = 0, dayOffset: Int = 0) -> Date {
        let target = Calendar.current.date(byAdding: .day, value: dayOffset, to: day)!
        return Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: target)!
    }

    var blocked: Set<ApplicationToken> {
        shields.currentShields().applications
    }

    var blockedDomains: Set<String> {
        shields.currentShields().customDomains
    }

    var appDeletionBlocked: Bool {
        shields.denyAppRemoval
    }

    func apps(_ ids: UInt8...) -> Set<ApplicationToken> {
        Set(ids.map(TokenFixtures.app))
    }

    func registeredEnd(of activityName: String) throws -> Date {
        let schedule = try #require(activity.registeredSchedule(for: DeviceActivityName(activityName)))
        return try #require(Calendar.current.date(from: schedule.intervalEnd))
    }

    func passTime(to date: Date) {
        clock.now = date
    }

    func wake(at date: Date) {
        clock.now = date
        screenTime.reconcile()
    }

    func openApp(at date: Date) {
        clock.now = date
        timedUnblock.reconcile(screenTimeService: screenTime)
        scheduleService.registerAll(schedules, screenTimeService: screenTime, constrainedTo: mainConstraint)
    }

    var mainConstraint: SelectionConstraint? {
        constrainSchedules ? main.effectiveConstraint(customDomainsEnabled: settings.enableCustomDomains) : nil
    }

    @discardableResult
    func updateMain(apps: [UInt8]? = nil, domains: [String]? = nil) -> Bool {
        updateMain(
            selection: apps.map { TokenFixtures.selection(apps: $0) } ?? main.selection,
            domains: domains
        )
    }

    @discardableResult
    func updateMain(selection nextSelection: FamilyActivitySelection, domains: [String]? = nil) -> Bool {
        let oldSelection = main.selection
        let oldDomains = main.customDomains
        let nextDomains = domains ?? oldDomains
        guard
            BlockActions.updateMainSelection(
                from: oldSelection,
                oldCustomDomains: oldDomains,
                to: nextSelection,
                newCustomDomains: nextDomains,
                schedules: schedules,
                settings: settings,
                screenTimeService: screenTime,
                timedUnblockService: timedUnblock,
                scheduleService: scheduleService
            )
        else { return false }
        main.selection = nextSelection
        main.customDomains = nextDomains
        return true
    }

    @discardableResult
    func setCustomDomainsEnabled(_ enabled: Bool) -> Bool {
        #expect(enabled || screenTime.activeShieldCount() == 0)
        return BlockActions.setCustomDomainsEnabled(
            enabled,
            settings: settings,
            schedules: schedules,
            mainSelection: main,
            screenTimeService: screenTime,
            timedUnblockService: timedUnblock,
            scheduleService: scheduleService
        )
    }

    func blockAll() {
        _ = BlockActions.blockAll(
            mainSelection: main,
            settings: settings,
            screenTimeService: screenTime,
            timedUnblockService: timedUnblock
        )
    }

    func unblockAllPermanently() {
        _ = screenTime.unblockAll(blockAllPreventsAppDelete: settings.blockAllPreventsAppDelete)
    }

    func blockGroup(_ group: AppGroup) {
        _ = BlockActions.blockGroup(
            group,
            settings: settings,
            screenTimeService: screenTime,
            timedUnblockService: timedUnblock
        )
    }

    func unblockGroupPermanently(_ group: AppGroup) {
        _ = screenTime.unblock(selection: group.selection, customDomains: group.customDomains)
    }

    @discardableResult
    func unblockAllTimed(_ duration: TimedUnblockDuration) throws -> UnblockTiming {
        try timedUnblock.startMain(
            duration: duration,
            mainSelection: main,
            settings: settings,
            screenTimeService: screenTime
        )
    }

    func unblockGroupTimed(_ group: AppGroup, _ duration: TimedUnblockDuration) throws {
        try timedUnblock.startGroup(
            duration: duration,
            groupId: group.id,
            selection: group.selection,
            customDomains: group.customDomains,
            screenTimeService: screenTime
        )
    }

    func blockAllNow() {
        blockAll()
    }

    func emergencyUnblock() {
        _ = BlockActions.emergencyUnblock(
            schedules: schedules,
            screenTimeService: screenTime,
            timedUnblockService: timedUnblock,
            scheduleService: scheduleService,
            usageLimitService: usageLimits,
            recordUse: {}
        )
    }

    func group(_ apps: [UInt8], domains: [String] = []) -> AppGroup {
        AppGroup(name: "G", selection: TokenFixtures.selection(apps: apps), customDomains: domains)
    }

    @discardableResult
    func addSchedule(
        _ apps: [UInt8],
        domains: [String] = [],
        from start: (Int, Int),
        minutes: Int,
        block: Bool,
        timed: Bool = true,
        weekdays: Set<Int> = Set(1...7)
    ) throws -> BlockSchedule {
        try addSchedule(
            selection: TokenFixtures.selection(apps: apps),
            domains: domains,
            from: start,
            minutes: minutes,
            block: block,
            timed: timed,
            weekdays: weekdays
        )
    }

    @discardableResult
    func addSchedule(
        selection: FamilyActivitySelection,
        domains: [String] = [],
        from start: (Int, Int),
        minutes: Int,
        block: Bool,
        timed: Bool = true,
        weekdays: Set<Int> = Set(1...7)
    ) throws -> BlockSchedule {
        let schedule = BlockSchedule(
            name: "S\(schedules.count)",
            selection: selection,
            startHour: start.0,
            startMinute: start.1,
            durationMinutes: minutes,
            weekdays: weekdays,
            shouldBlock: block,
            isTimed: timed,
            isEnabled: true,
            customDomains: domains
        )
        schedules.append(schedule)
        try save(schedule)
        return schedule
    }

    func save(_ schedule: BlockSchedule) throws {
        try scheduleService.syncAndPersist(
            schedule,
            allSchedules: schedules,
            screenTimeService: screenTime,
            constrainedTo: mainConstraint
        )
    }

    func update(_ schedule: BlockSchedule, edit: (BlockSchedule) -> Void) throws {
        try scheduleService.update(
            schedule,
            allSchedules: schedules,
            screenTimeService: screenTime,
            constrainedTo: mainConstraint,
            edit: edit
        )
    }

    func toggle(_ schedule: BlockSchedule) throws {
        try scheduleService.toggleEnabled(
            schedule,
            allSchedules: schedules,
            screenTimeService: screenTime,
            constrainedTo: mainConstraint
        )
    }

    func delete(_ schedule: BlockSchedule) throws {
        let remaining = schedules.filter { $0.id != schedule.id }
        try scheduleService.remove(
            schedule,
            remaining: remaining,
            screenTimeService: screenTime,
            constrainedTo: mainConstraint
        )
        schedules = remaining
    }
}
