import FamilyControls
import Foundation
import ManagedSettings
import SwiftData
import Testing

@testable import Normal

@MainActor
struct BlockingMigrationTests {
    private func legacyShields(_ h: BlockingHarness, apps: [UInt8], domains: [String] = [], deny: Bool = false) {
        var plan = ShieldPlan()
        plan.applications = Set(apps.map(TokenFixtures.app))
        plan.customDomains = Set(domains)
        plan.denyAppRemoval = deny
        h.shields.apply(plan)
    }

    private func legacySchedule(
        _ h: BlockingHarness,
        apps: [UInt8],
        from start: (Int, Int),
        minutes: Int,
        block: Bool,
        timed: Bool = true,
        monitored: Bool = true
    ) throws -> ScheduleDTO {
        let dto = try ScheduleDTO(
            id: UUID(),
            name: "Legacy",
            selectionData: TokenFixtures.selection(apps: apps).toData(),
            startHour: start.0,
            startMinute: start.1,
            durationMinutes: minutes,
            weekdays: Set(1...7),
            shouldBlock: block,
            isTimed: timed
        )
        h.store.schedules.append(dto)
        if monitored {
            h.activity.monitoredActivityNames.insert(SharedConstants.scheduleActivityName(for: dto.id))
        }
        return dto
    }

    private func legacyTimedUnblock(
        _ h: BlockingHarness,
        apps: [UInt8],
        group: Bool,
        endDate: Date,
        domains: [String]? = nil,
        preventsAppDelete: Bool? = nil
    ) throws {
        let groupID = UUID()
        try h.store.timedUnblocks.append(
            TimedUnblockDTO(
                id: group ? groupID.uuidString : TimedUnblockService.mainID,
                selectionData: TokenFixtures.selection(apps: apps).toData(),
                endDate: endDate,
                activityName: group ? SharedConstants.groupTimedUnblockActivityName(for: groupID) : SharedConstants.mainTimedUnblockActivityName,
                isGroupUnblock: group,
                blockAllPreventsAppDelete: preventsAppDelete,
                customDomains: domains
            ))
    }

    @Test func existingShieldsCarryOverUnchangedWhenNoWindowIsOpen() {
        let h = BlockingHarness()
        legacyShields(h, apps: [1, 2], deny: true)

        h.wake(at: h.at(8))

        #expect(h.blocked == h.apps(1, 2))
        #expect(h.appDeletionBlocked)
        #expect(h.store.manualBlockState != nil)
    }

    @Test func migrationRunsOnceAndThenRepairsStaleWrites() {
        let h = BlockingHarness()
        legacyShields(h, apps: [1, 2])
        h.wake(at: h.at(8))

        legacyShields(h, apps: [1])
        h.wake(at: h.at(8, 5))

        #expect(h.blocked == h.apps(1, 2))
    }

    @Test func stuckUnblockScheduleAppIsRepaired() throws {
        let h = BlockingHarness()
        legacyShields(h, apps: [2, 3])
        _ = try legacySchedule(h, apps: [1], from: (12, 0), minutes: 180, block: false)

        h.wake(at: h.at(17, 25))

        #expect(h.blocked == h.apps(1, 2, 3))
    }

    @Test func unblockWindowOpenAtMigrationStaysOpenThenReblocks() throws {
        let h = BlockingHarness()
        legacyShields(h, apps: [2, 3])
        _ = try legacySchedule(h, apps: [1], from: (12, 0), minutes: 180, block: false)

        h.wake(at: h.at(13))
        #expect(h.blocked == h.apps(2, 3))
        h.wake(at: h.at(15))
        #expect(h.blocked == h.apps(1, 2, 3))
    }

    @Test func blockWindowOpenAtMigrationFailsClosed() throws {
        let h = BlockingHarness()
        legacyShields(h, apps: [1])
        _ = try legacySchedule(h, apps: [1], from: (9, 0), minutes: 480, block: true)

        h.wake(at: h.at(10))
        #expect(h.blocked == h.apps(1))
        h.wake(at: h.at(17, 30))
        #expect(h.blocked == h.apps(1))

        h.unblockGroupPermanently(h.group([1]))
        #expect(h.blocked.isEmpty)
    }

    @Test func permanentUnblockAllOverrideIsHonoured() throws {
        let h = BlockingHarness()
        _ = try legacySchedule(h, apps: [1], from: (9, 0), minutes: 480, block: true)
        _ = try legacySchedule(h, apps: [2], from: (12, 0), minutes: 60, block: false)
        h.store.scheduleOverrideActive = true
        h.store.scheduleOverrideSince = h.at(10)

        h.wake(at: h.at(11))
        #expect(h.blocked.isEmpty)
        h.wake(at: h.at(13, 30))
        #expect(h.blocked.isEmpty)
        h.wake(at: h.at(9, 30, dayOffset: 1))
        #expect(h.blocked == h.apps(1))
    }

    @Test func legacyOverrideWithoutTimestampSuppressesTheRunningWindow() throws {
        let h = BlockingHarness()
        _ = try legacySchedule(h, apps: [1], from: (9, 0), minutes: 480, block: true)
        h.store.scheduleOverrideActive = true

        h.wake(at: h.at(11))
        #expect(h.blocked.isEmpty)
        h.wake(at: h.at(9, 30, dayOffset: 1))
        #expect(h.blocked == h.apps(1))
    }

    @Test func mainTimedUnblockWithoutStartDateExpiresIntoTheMainList() throws {
        let h = BlockingHarness()
        legacyShields(h, apps: [], deny: false)
        try legacyTimedUnblock(h, apps: [1, 2, 3], group: false, endDate: h.at(10, 30).addingTimeInterval(0.6), preventsAppDelete: true)

        h.wake(at: h.at(10))
        #expect(h.blocked.isEmpty)
        #expect(!h.appDeletionBlocked)

        h.wake(at: h.at(10, 30))
        #expect(h.blocked == h.apps(1, 2, 3))
        #expect(h.appDeletionBlocked)
    }

    @Test func groupTimedUnblockAtMigrationReblocksAtExpiry() throws {
        let h = BlockingHarness()
        legacyShields(h, apps: [2, 3])
        try legacyTimedUnblock(h, apps: [1], group: true, endDate: h.at(10, 30))

        h.wake(at: h.at(10))
        #expect(h.blocked == h.apps(2, 3))
        h.wake(at: h.at(10, 30))
        #expect(h.blocked == h.apps(1, 2, 3))
    }

    @Test func blockingAGroupBeforeFirstLaunchKeepsTheOldBreakItemsIndependent() throws {
        let h = BlockingHarness(mainApps: [1, 2])
        try legacyTimedUnblock(h, apps: [1], group: true, endDate: h.at(10))
        let timer = try #require(h.store.timedUnblocks.first)
        let id = try #require(UUID(uuidString: timer.id))
        let group = AppGroup(id: id, name: "Social", selection: TokenFixtures.selection(apps: [1]))
        h.blockGroup(group)
        h.passTime(to: h.at(9))
        try h.unblockAllTimed(.thirtyMinutes)
        let replacement = SelectionConstraint(selection: TokenFixtures.selection(apps: [2]), customDomains: [], customDomainsEnabled: false)
        try #require(
            BlockActions.saveGroupSelection(
                replacement, for: group, timedUnblockService: h.timedUnblock, screenTimeService: h.screenTime,
                hasEditAccess: { h.blocked.isEmpty }
            ))

        h.wake(at: h.at(9, 30))
        #expect(h.blocked == h.apps(1, 2))
    }

    @Test func schedulesWithoutEnabledFlagFallBackToMonitoredActivities() throws {
        let h = BlockingHarness()
        legacyShields(h, apps: [3])
        _ = try legacySchedule(h, apps: [1], from: (12, 0), minutes: 60, block: false, monitored: true)
        _ = try legacySchedule(h, apps: [2], from: (12, 0), minutes: 60, block: false, monitored: false)

        h.wake(at: h.at(8))

        #expect(h.blocked == h.apps(1, 3))
    }

    private func legacyMailUnblock(_ h: BlockingHarness, domains: [String] = []) throws -> BlockSchedule {
        let mail = BlockSchedule(
            name: "Mail", selection: TokenFixtures.selection(apps: [1, 4]),
            startHour: 12, startMinute: 0, durationMinutes: 180, weekdays: Set(1...7),
            shouldBlock: false, isTimed: true, isEnabled: true, customDomains: domains
        )
        h.store.schedules = [try #require(mail.toDTO())].map {
            ScheduleDTO(
                id: $0.id, name: $0.name, selectionData: $0.selectionData,
                startHour: $0.startHour, startMinute: $0.startMinute, durationMinutes: $0.durationMinutes,
                weekdays: $0.weekdays, shouldBlock: $0.shouldBlock, isTimed: $0.isTimed,
                customDomains: $0.customDomains
            )
        }
        h.activity.monitoredActivityNames.insert(SharedConstants.scheduleActivityName(for: mail.id))
        return mail
    }

    @Test(arguments: [true, false])
    func firstAppLaunchRepairsOnlySelectedLegacyUnblocks(mailSelected: Bool) throws {
        let h = BlockingHarness(mainApps: mailSelected ? [1, 2, 3, 4] : [2, 3, 4])
        legacyShields(h, apps: [2, 3, 5])
        try legacyTimedUnblock(h, apps: [6], group: true, endDate: h.at(14))
        let mail = try legacyMailUnblock(h)

        h.clock.now = h.at(13)
        h.timedUnblock.reconcile(screenTimeService: h.screenTime)
        h.scheduleService.registerAll([mail], selection: h.mainConstraint, screenTimeService: h.screenTime)

        #expect(mail.isEnabled == mailSelected)
        let atRegistration = mailSelected ? h.apps(2, 3, 5) : h.apps(2, 3, 4, 5)
        #expect(h.blocked == atRegistration)
        h.wake(at: h.at(15))
        #expect(h.blocked == h.main.selection.applicationTokens.union(h.apps(5, 6)))
    }

    @Test(arguments: [false, true])
    func firstSaveAfterStorageRecoversKeepsTheSelectedLegacyBlock(addingWebsite: Bool) throws {
        let h = BlockingHarness(mainApps: [4], customDomains: ["news.com"])
        let mail = try legacyMailUnblock(h, domains: ["video.com"])
        h.passTime(to: h.at(13))
        h.store.lockURL = nil
        h.timedUnblock.reconcile(screenTimeService: h.screenTime)
        h.store.lockURL = FakeSharedStore.testLockURL

        if addingWebsite {
            let editor = MainSelectionEditor(
                screenTime: h.screenTime, timers: h.timedUnblock, scheduleService: h.scheduleService, schedules: [mail],
                hasEditAccess: { true }
            )
            try #require(editor.save(h.main, selection: h.main.selection, domains: ["news.com", "video.com"], settings: h.settings))
        } else {
            try #require(h.scheduleService.registerAll([mail], selection: h.mainConstraint, screenTimeService: h.screenTime))
        }

        #expect(!mail.isEnabled)
        #expect(h.blocked == h.apps(4))
        #expect(h.blockedDomains.isEmpty)
    }

    private func missedRegistration(at hour: Int) throws -> (BlockingHarness, BlockSchedule, ModelContainer) {
        let container = try InMemoryModelContainer.make()
        let pending = PendingEdits(container: container, directory: .temporaryDirectory.appending(path: UUID().uuidString))
        let h = BlockingHarness(mainApps: [2, 4], startingAt: hour, pendingEdits: pending)
        legacyShields(h, apps: [2])
        let mail = try legacyMailUnblock(h)
        container.mainContext.insert(h.main)
        container.mainContext.insert(h.settings)
        container.mainContext.insert(mail)
        try container.mainContext.save()

        h.store.lockURL = nil
        h.timedUnblock.reconcile(screenTimeService: h.screenTime)
        try #require(!h.scheduleService.registerAll([mail], selection: h.mainConstraint, screenTimeService: h.screenTime))
        h.store.lockURL = FakeSharedStore.testLockURL

        return (h, mail, container)
    }

    @Test func firstBreakAfterRegistrationFailureOnlyRestoresSelectedApps() throws {
        let (h, mail, _) = try missedRegistration(at: 8)

        try h.unblockAllTimed(.fifteenMinutes)
        #expect(h.blocked.isEmpty)
        h.wake(at: h.at(8, 15))

        #expect(h.blocked == h.apps(2, 4))
        #expect(!mail.isEnabled)
    }

    @Test func firstRefreshAfterMigrationEndsAStaleUnblockBeforeAGroupBreak() throws {
        let (h, _, container) = try missedRegistration(at: 13)
        h.wake(at: h.at(13))

        h.timedUnblock.refresh(screenTimeService: h.screenTime)
        #expect(h.blocked == h.apps(2, 4))
        #expect(try ModelContext(container).fetch(FetchDescriptor<BlockSchedule>()).first?.isEnabled == false)

        try h.unblockGroupTimed(h.group([2]), .fifteenMinutes)
        #expect(h.blocked == h.apps(4))
        h.wake(at: h.at(13, 15))
        #expect(h.blocked == h.apps(2, 4))
    }

    @Test func deletingAnOldUnblockAfterStorageRecoversOnlyRestoresSelectedApps() throws {
        let h = BlockingHarness(mainApps: [4], startingAt: 13)
        let mail = try legacyMailUnblock(h)
        let container = try InMemoryModelContainer.make(storing: h.main, mail)

        try h.scheduleService.remove(
            mail, remaining: [], screenTimeService: h.screenTime, hasEditAccess: { h.screenTime.activeShieldCount() == 0 }
        )

        #expect(try ModelContext(container).fetchCount(FetchDescriptor<BlockSchedule>()) == 0)
        #expect(h.blocked == h.apps(4))
    }

    @Test func interruptedUpgradeKeepsOnlyTheLegacyBlockThatSurvivedTheEdit() throws {
        let h = BlockingHarness(mainApps: [4], customDomains: ["news.com"], startingAt: 13)
        let mail = try legacyMailUnblock(h, domains: ["news.com"])
        let next = try relaunchAfterRestoringApps([1, 4], in: h, with: mail)

        #expect(next.blocked == next.apps(4))
        #expect(next.blockedDomains.isEmpty)
    }

    @Test func restoringAnAppCannotReviveTheOldLunchUnblockAfterAnInterruptedRepair() throws {
        let h = BlockingHarness(mainApps: [1, 2])
        let lunch = try h.addSchedule([1, 2], from: (9, 0), minutes: 120, block: false)
        h.blockGroup(h.group([1]))
        h.wake(at: h.at(9, 10))
        try h.update(lunch) { $0.isTimed = false }
        h.main.selection = TokenFixtures.selection(apps: [1])
        lunch.selection = h.main.selection
        lunch.isEnabled = false

        let next = try relaunchAfterRestoringApps([1, 2], in: h, with: lunch)

        #expect(next.blocked == next.apps(1))
    }

    private func relaunchAfterRestoringApps(
        _ apps: [UInt8], in h: BlockingHarness, with schedule: BlockSchedule
    ) throws -> BlockingHarness {
        let container = try InMemoryModelContainer.make(storing: h.main, schedule)
        let original = h.mainConstraint
        let next = BlockingHarness()
        next.passTime(to: h.clock.now)
        next.activity.monitoredActivityNames = h.activity.monitoredActivityNames
        next.store.schedules = h.store.schedules
        next.store.manualBlockState = h.store.manualBlockState
        next.store.customDomainsEnabled = original.customDomainsEnabled
        h.store.didSaveManualBlockState = { state in
            do {
                let stored = try SelectionConstraint(in: ModelContext(container), customDomainsEnabled: original.customDomainsEnabled)
                if stored == original { next.store.manualBlockState = state }
            } catch {
                Issue.record(error)
            }
        }
        let editor = MainSelectionEditor(
            screenTime: h.screenTime, timers: h.timedUnblock, scheduleService: h.scheduleService, schedules: [schedule],
            hasEditAccess: { true }
        )
        let restored = TokenFixtures.selection(apps: apps)
        try #require(editor.save(h.main, selection: restored, domains: [], settings: h.settings))

        let reader = ModelContext(container)
        let selection = try SelectionConstraint(in: reader, customDomainsEnabled: original.customDomainsEnabled)
        try #require(selection.selection == restored && selection.domains.isEmpty)
        let schedules = try reader.fetch(FetchDescriptor<BlockSchedule>())
        try #require(next.scheduleService.registerAll(schedules, selection: selection, screenTimeService: next.screenTime))
        return next
    }

    @Test func blockAfterLegacyUnblockAllDoesNotSpreadToAnAddedWebsite() throws {
        let h = BlockingHarness(mainApps: [1], customDomains: ["first.com"])
        legacyShields(h, apps: [1])
        h.store.scheduleOverrideActive = true
        h.wake(at: h.at(8))
        h.passTime(to: h.at(8, 1))
        try h.unblockAllTimed(.fifteenMinutes)

        try #require(h.updateMain(domains: ["first.com", "added.com"]))
        h.wake(at: h.at(8, 16))
        #expect(h.blocked == h.apps(1))
        #expect(h.blockedDomains.isEmpty)

        h.blockAll()
        h.passTime(to: h.at(8, 17))
        try h.unblockAllTimed(.fifteenMinutes)
        try #require(h.updateMain(domains: ["first.com", "added.com", "later.com"]))
        h.wake(at: h.at(8, 32))
        #expect(h.blockedDomains == ["first.com", "added.com", "later.com"])
    }

    @Test func firstWebsiteAdditionDuringALegacyBreakDoesNotInventABlock() throws {
        let h = BlockingHarness(mainApps: [1], customDomains: ["first.com"])
        try legacyTimedUnblock(h, apps: [1], group: false, endDate: h.at(9))
        h.store.lockURL = nil
        h.wake(at: h.at(8))
        h.store.lockURL = FakeSharedStore.testLockURL

        try #require(h.updateMain(domains: ["first.com", "added.com"]))
        h.wake(at: h.at(9))

        #expect(h.blocked == h.apps(1))
        #expect(h.blockedDomains.isEmpty)
    }

    @Test(arguments: [("www.www.news.com", "news.com"), ("news.com", "www.www.news.com")])
    func overlappingLegacyWebsiteBreaksEndAtTheLastDeadline(earlier: String, later: String) throws {
        let h = BlockingHarness(mainApps: [], customDomains: ["news.com", "video.com"])
        try legacyTimedUnblock(h, apps: [], group: true, endDate: h.at(9), domains: [earlier, "video.com"])
        try legacyTimedUnblock(h, apps: [], group: true, endDate: h.at(10), domains: [later])

        h.wake(at: h.at(8))
        #expect(h.blockedDomains.isEmpty)

        h.wake(at: h.at(9))
        #expect(h.blockedDomains == ["video.com"])

        h.wake(at: h.at(10))
        #expect(h.blockedDomains == ["news.com", "video.com"])
    }

    @Test func legacyCustomDomainFilterCarriesOver() {
        let h = BlockingHarness(customDomains: ["b.com"])
        legacyShields(h, apps: [1], domains: ["b.com"])

        h.wake(at: h.at(8))

        #expect(h.blocked == h.apps(1))
        #expect(h.blockedDomains == ["b.com"])
    }

    @Test func legacyWebsiteAliasesShareManualActionsAndGroupBreaks() throws {
        let h = BlockingHarness(mainApps: [1], customDomains: ["www.www.video.com", "news.com", "social.com"])
        var state = ManualBlockState()
        state.blockAll(h.main.selection, customDomains: ["social.com"], at: h.at(8))
        state.customDomains.set(["www.video.com", "www.news.com"], blocked: true, at: h.at(8))
        state.customDomains.set(["news.com"], blocked: false, at: h.at(8))
        state.customDomains.set(["www.social.com"], blocked: false, at: h.at(8, 30))
        let suite = "website-legacy-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SharedStore(defaults: defaults)
        store.saveManualBlockState(state)
        h.store.saveManualBlockState(try #require(store.loadManualBlockState()))

        h.openApp(at: h.at(9))
        #expect(h.blockedDomains == ["video.com", "news.com"])
        try h.unblockGroupTimed(h.group([1], domains: ["www.www.video.com"]), .thirtyMinutes)
        #expect(h.blockedDomains == ["news.com"])
        h.wake(at: h.at(9, 30))
        #expect(h.blockedDomains == ["video.com", "news.com"])
    }

    @Test func manualStatePersistsThroughTheRealSharedStore() throws {
        let defaults = try #require(UserDefaults(suiteName: "manual-\(UUID().uuidString)"))
        let store = SharedStore(defaults: defaults)
        var state = ManualBlockState()
        state.blockAll(TokenFixtures.selection(apps: [1, 2]), customDomains: ["A.com"], at: Date(timeIntervalSince1970: 100))
        let items = GroupItems(TokenFixtures.selection(apps: [3], categories: [5], webDomains: [4]), customDomains: ["b.com"])
        state.blockGroup(UUID(), items: items, at: Date(timeIntervalSince1970: 110))
        state.setAppDeletionBlocked(true, at: Date(timeIntervalSince1970: 100))

        store.saveManualBlockState(state)

        #expect(store.loadManualBlockState() == state)
        #expect(store.loadManualBlockState()?.customDomains.blockedTokens == ["a.com"])
    }

    @Test func unreadableManualStateIsTreatedAsMissing() throws {
        let defaults = try #require(UserDefaults(suiteName: "manual-\(UUID().uuidString)"))
        defaults.set(Data("garbage".utf8), forKey: SharedConstants.DefaultsKey.manualBlockState)

        #expect(SharedStore(defaults: defaults).loadManualBlockState() == nil)
    }

    @Test func legacyUntimedUnblockScheduleDoesNotOverrideALaterBlock() throws {
        let h = BlockingHarness()
        legacyShields(h, apps: [1, 2])
        _ = try legacySchedule(h, apps: [1], from: (6, 0), minutes: 15, block: false, timed: false)

        h.wake(at: h.at(8))
        #expect(h.blocked == h.apps(1, 2))

        h.wake(at: h.at(6, 1, dayOffset: 1))
        #expect(h.blocked == h.apps(2))
    }

    @Test func legacyUntimedBlockScheduleDoesNotReblockALaterUnblock() throws {
        let h = BlockingHarness()
        legacyShields(h, apps: [])
        _ = try legacySchedule(h, apps: [1], from: (6, 0), minutes: 15, block: true, timed: false)

        h.wake(at: h.at(8))
        #expect(h.blocked.isEmpty)

        h.wake(at: h.at(6, 1, dayOffset: 1))
        #expect(h.blocked == h.apps(1))
    }

    @Test func appsBlockedAfterALegacyOverrideBeatOlderWindows() throws {
        let h = BlockingHarness()
        legacyShields(h, apps: [1])
        _ = try legacySchedule(h, apps: [1], from: (9, 0), minutes: 180, block: false)
        h.store.scheduleOverrideActive = true
        h.store.scheduleOverrideSince = h.at(10)

        h.wake(at: h.at(11))
        #expect(h.blocked == h.apps(1))
        h.wake(at: h.at(9, 30, dayOffset: 1))
        #expect(h.blocked.isEmpty)
        h.wake(at: h.at(12, 0, dayOffset: 1))
        #expect(h.blocked == h.apps(1))
    }

    @Test func expiredTimedUnblockThatNeverReblockedIsRestoredOnFirstLaunch() throws {
        let h = BlockingHarness()
        legacyShields(h, apps: [], deny: false)
        try legacyTimedUnblock(h, apps: [1, 2, 3], group: false, endDate: h.at(7), preventsAppDelete: true)

        h.openApp(at: h.at(8))

        #expect(h.blocked == h.apps(1, 2, 3))
        #expect(h.appDeletionBlocked)
        #expect(h.store.timedUnblocks.isEmpty)
    }

    @Test func manualRecordDoesNotDependOnDictionaryEncoding() throws {
        var state = ManualBlockState()
        state.blockAll(TokenFixtures.selection(apps: [1, 2]), customDomains: ["a.com"], at: Date(timeIntervalSince1970: 50))
        let plist =
            try PropertyListSerialization.propertyList(
                from: PropertyListEncoder().encode(state), format: nil
            ) as? [String: Any]
        let applications = plist?["applications"] as? [String: Any]

        #expect(applications?["entries"] is [[String: Any]])
    }

    @Test func nestedUnblockInsideABlockScheduleIsNotRepairedIntoAPermanentBlock() throws {
        let h = BlockingHarness()
        legacyShields(h, apps: [])
        _ = try legacySchedule(h, apps: [1], from: (9, 0), minutes: 480, block: true)
        _ = try legacySchedule(h, apps: [1], from: (12, 0), minutes: 60, block: false)

        h.wake(at: h.at(8))
        #expect(h.blocked.isEmpty)
        h.wake(at: h.at(10))
        #expect(h.blocked == h.apps(1))
        h.wake(at: h.at(12, 30))
        #expect(h.blocked.isEmpty)
        h.wake(at: h.at(13, 30))
        #expect(h.blocked == h.apps(1))
        h.wake(at: h.at(18))
        #expect(h.blocked.isEmpty)
    }

    @Test func unreadableScheduleSelectionIsSkippedDuringMigration() {
        let h = BlockingHarness()
        legacyShields(h, apps: [2])
        h.store.schedules.append(
            ScheduleDTO(
                id: UUID(), name: "Corrupt", selectionData: Data("garbage".utf8),
                startHour: 12, startMinute: 0, durationMinutes: 60, weekdays: Set(1...7),
                shouldBlock: false, isTimed: true, isEnabled: true
            ))

        h.wake(at: h.at(12, 30))

        #expect(h.blocked == h.apps(2))
    }

    @Test func legacyCategoriesCarryOver() {
        let h = BlockingHarness()
        var plan = ShieldPlan()
        plan.categories = [TokenFixtures.category(1)]
        plan.webDomains = [TokenFixtures.webDomain(2)]
        h.shields.apply(plan)

        h.wake(at: h.at(8))

        #expect(h.shields.currentShields().categories == [TokenFixtures.category(1)])
        #expect(h.shields.currentShields().webDomains == [TokenFixtures.webDomain(2)])
    }

    private struct Version15ScheduleDTO: Codable {
        let id: UUID
        let name: String
        let selectionData: Data
        let startHour: Int
        let startMinute: Int
        let durationMinutes: Int
        let weekdays: Set<Int>
        let shouldBlock: Bool
        let isTimed: Bool
        let encodedCustomDomains: [String]?
    }

    private func version15Device(overrideFlag: Bool) throws -> (ScreenTimeService, InMemoryShieldStore, SharedStore) {
        let defaults = try #require(UserDefaults(suiteName: "v15-\(UUID().uuidString)"))
        let mail = try Version15ScheduleDTO(
            id: UUID(), name: "Mail", selectionData: TokenFixtures.selection(apps: [1]).toData(),
            startHour: 12, startMinute: 0, durationMinutes: 180, weekdays: Set(1...7),
            shouldBlock: false, isTimed: true, encodedCustomDomains: nil
        )
        defaults.set(try PropertyListEncoder().encode([mail]), forKey: SharedConstants.DefaultsKey.schedules)
        if overrideFlag {
            defaults.set(true, forKey: SharedConstants.DefaultsKey.scheduleOverride)
        }
        let activity = FakeDeviceActivityCenter()
        activity.monitoredActivityNames.insert(SharedConstants.scheduleActivityName(for: mail.id))
        let shields = InMemoryShieldStore(startBlocked: false)
        var stuck = ShieldPlan()
        stuck.applications = [TokenFixtures.app(2)]
        shields.apply(stuck)
        let store = SharedStore(defaults: defaults)
        let afterWindow = Calendar.current.date(bySettingHour: 17, minute: 0, second: 0, of: .now.addingTimeInterval(86400))!
        let service = ScreenTimeService(
            defaults: defaults, shield: shields, sharedStore: store, activityCenter: activity,
            clock: { afterWindow }
        )
        return (service, shields, store)
    }

    @Test func version15GroupBreakReblocksAtItsRegisteredSecond() throws {
        let suite = "v15-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let group = UUID()
        let deadline = Date(timeIntervalSinceReferenceDate: 810_001_800)
        let timer: [String: Any] = [
            "id": group.uuidString,
            "activityName": "timedUnblock_group_\(group.uuidString)",
            "isGroupUnblock": true,
            "selectionData": try TokenFixtures.selection(apps: [1]).toData(),
            "encodedCustomDomains": [String](),
            "startDate": Date(timeIntervalSinceReferenceDate: 810_000_000.6),
            "endDate": Date(timeIntervalSinceReferenceDate: 810_001_800.6),
        ]
        defaults.set(try PropertyListSerialization.data(fromPropertyList: [timer], format: .binary, options: 0), forKey: "timedUnblocks_v1")
        let store = SharedStore(defaults: defaults)
        let widget = WidgetSharedStore(defaults: defaults)
        let shields = InMemoryShieldStore(startBlocked: false)
        let before = deadline.addingTimeInterval(-1)

        let restored = TimedUnblockService(
            activityCenter: FakeDeviceActivityCenter(), sharedStore: store, clock: { before }, onExpirationAt: { _ in })
        #expect(restored.groupUnblockEndDate(groupId: group) == deadline)
        ShieldReconciler.reconcile(sharedStore: store, shields: shields, monitoredActivities: [], at: before)
        #expect(shields.currentShields().applications.isEmpty)
        #expect(widget.groupState(forGroupId: group, now: before) == .unblocked(until: deadline))

        ShieldReconciler.reconcile(sharedStore: store, shields: shields, monitoredActivities: [], at: deadline)
        #expect(shields.currentShields().applications == [TokenFixtures.app(1)])
        #expect(store.loadTimedUnblocks().isEmpty)
    }

    @Test func version15DataMigratesThroughTheRealSharedStore() throws {
        let (service, shields, store) = try version15Device(overrideFlag: false)

        service.reconcile()

        #expect(shields.currentShields().applications == [TokenFixtures.app(1), TokenFixtures.app(2)])
        #expect(store.loadManualBlockState()?.migratedAt != nil)
    }

    @Test func version15PermanentUnblockAllSkipsTheRepairThroughTheRealSharedStore() throws {
        let (service, shields, _) = try version15Device(overrideFlag: true)

        service.reconcile()

        #expect(shields.currentShields().applications == [TokenFixtures.app(2)])
    }
}
