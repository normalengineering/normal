import FamilyControls
import Foundation
import SwiftData
import Testing

@testable import Normal

@MainActor
struct AppBlockIntentPerformerTests {
    private let container: ModelContainer
    private let screenTime = FakeScreenTimeService()
    private let activity = FakeDeviceActivityCenter()
    private let store = FakeSharedStore()
    private let timedUnblock: TimedUnblockService
    private let performer: AppBlockIntentPerformer

    init() throws {
        container = try InMemoryModelContainer.make()
        timedUnblock = TimedUnblockService(activityCenter: activity, sharedStore: store, onExpirationAt: { _ in true })
        performer = AppBlockIntentPerformer(
            container: container,
            screenTimeService: screenTime,
            timedUnblockService: timedUnblock,
            syncsExternalSurfaces: false
        )
    }

    private var context: ModelContext {
        container.mainContext
    }

    @discardableResult
    private func seed(
        onboarded: Bool = true,
        globalKey: Bool = true,
        mainDomains: [String] = ["example.com"]
    ) throws -> Settings {
        let settings = Settings()
        settings.hasCompletedOnboarding = onboarded
        settings.enableCustomDomains = true
        context.insert(settings)
        context.insert(SelectedApps(selection: FamilyActivitySelection(), customDomains: mainDomains))
        if globalKey {
            context.insert(Key(name: "global", type: .qr, rawValue: "g"))
        }
        try context.save()
        return settings
    }

    // MARK: - blockAll

    @Test func blockAllAppliesShieldAndReportsNewBlock() throws {
        try seed()
        screenTime.stubBlockStatus = .none

        let outcome = try performer.blockAll()

        #expect(screenTime.blockAllCalled)
        #expect(screenTime.blockAllCustomDomains == ["example.com"])
        #expect(!outcome.wasAlreadyBlocked)
    }

    @Test func blockAllReportsAlreadyBlocked() throws {
        try seed()
        screenTime.stubBlockStatus = .all

        let outcome = try performer.blockAll()

        #expect(outcome.wasAlreadyBlocked)
    }

    @Test func blockAllDuringTimedUnblockIsNotAlreadyBlocked() throws {
        try seed()
        screenTime.stubBlockStatus = .all
        try timedUnblock.startMain(
            duration: .fifteenMinutes,
            selection: FamilyActivitySelection(),
            screenTimeService: screenTime
        )

        let outcome = try performer.blockAll()

        #expect(!outcome.wasAlreadyBlocked)
        #expect(!timedUnblock.isMainUnblockActive)
    }

    @Test func blockAllRequiresSomethingSelected() throws {
        try seed(mainDomains: [])

        #expect(throws: BlockIntentError.noAppsSelected) {
            try performer.blockAll()
        }
        #expect(!screenTime.blockAllCalled)
    }

    @Test func blockAllRequiresCompletedSetup() throws {
        try seed(onboarded: false)

        #expect(throws: BlockIntentError.setupIncomplete) {
            try performer.blockAll()
        }
    }

    @Test func blockAllRequiresScreenTimeAuthorization() throws {
        try seed()
        screenTime.stubIsAuthorizedNow = false

        #expect(throws: BlockIntentError.screenTimeNotAuthorized) {
            try performer.blockAll()
        }
        #expect(!screenTime.blockAllCalled)
    }

    @Test func blockAllRequiresGlobalKey() throws {
        try seed(globalKey: false)
        context.insert(Key(name: "group", type: .qr, rawValue: "a", groupID: UUID()))
        try context.save()

        #expect(throws: BlockIntentError.noGlobalKey) {
            try performer.blockAll()
        }
    }

    // MARK: - blockGroup

    @Test func aStaleGroupCannotCancelAnExistingBreakThroughAShortcut() throws {
        try seed()
        let group = AppGroup(name: "Social", selection: TokenFixtures.selection(apps: [1]), customDomains: ["example.com"])
        context.insert(group)
        try context.save()
        try timedUnblock.startGroup(
            duration: .fifteenMinutes, groupId: group.id, selection: group.selection, screenTimeService: screenTime
        )

        #expect(throws: BlockIntentError.groupNeedsUpdate) {
            try performer.blockGroup(id: group.id)
        }
        #expect(timedUnblock.isGroupUnblockActive(groupId: group.id))
    }

    @Test func websiteOnlyGroupCannotReportSuccessWhenWebsitesAreOff() throws {
        let settings = try seed()
        settings.enableCustomDomains = false
        let group = AppGroup(name: "News", selection: FamilyActivitySelection(), customDomains: ["example.com"])
        context.insert(group)
        try context.save()

        #expect(throws: BlockIntentError.websitesDisabled) {
            try performer.blockGroup(id: group.id)
        }
    }

    @Test func blockGroupResolvesGroupById() throws {
        try seed(mainDomains: ["x.com"])
        let group = AppGroup(name: "Social", selection: FamilyActivitySelection(), customDomains: ["x.com"])
        context.insert(group)
        context.insert(AppGroup(name: "Games", selection: FamilyActivitySelection()))
        try context.save()

        let outcome = try performer.blockGroup(id: group.id)

        #expect(outcome == BlockOutcome(name: "Social", wasAlreadyBlocked: false))
        #expect(screenTime.blockCalled)
        #expect(screenTime.blockCustomDomains == ["x.com"])
    }

    @Test func blockGroupRequiresGlobalKeyEvenWithItsOwnKey() throws {
        try seed(globalKey: false)
        let group = AppGroup(name: "Social", selection: FamilyActivitySelection(), customDomains: ["example.com"])
        context.insert(group)
        context.insert(Key(name: "group", type: .qr, rawValue: "a", groupID: group.id))
        try context.save()

        #expect(throws: BlockIntentError.noGlobalKey) {
            try performer.blockGroup(id: group.id)
        }
        #expect(!screenTime.blockCalled)
    }

    @Test func blockGroupThrowsForDeletedGroup() throws {
        try seed()

        #expect(throws: BlockIntentError.groupNotFound) {
            try performer.blockGroup(id: UUID())
        }
        #expect(!screenTime.blockCalled)
    }

    @Test func blockGroupEndsTimedUnblock() throws {
        try seed()
        let group = AppGroup(name: "Social", selection: FamilyActivitySelection(), customDomains: ["example.com"])
        context.insert(group)
        try context.save()
        try timedUnblock.startGroup(
            duration: .fifteenMinutes,
            groupId: group.id,
            selection: group.selection,
            customDomains: group.customDomains,
            screenTimeService: screenTime
        )
        screenTime.stubBlockStatus = .all

        let outcome = try performer.blockGroup(id: group.id)

        #expect(!outcome.wasAlreadyBlocked)
        #expect(!timedUnblock.isGroupUnblockActive(groupId: group.id))
    }

    @Test func blockGroupReportsAlreadyBlocked() throws {
        try seed()
        let group = AppGroup(name: "Social", selection: FamilyActivitySelection(), customDomains: ["example.com"])
        context.insert(group)
        try context.save()
        screenTime.stubBlockStatus = .all

        let outcome = try performer.blockGroup(id: group.id)

        #expect(outcome.wasAlreadyBlocked)
    }

    @Test func blockAllThrowsAndPreservesActiveTimerWhenLockUnavailable() throws {
        try seed()
        try timedUnblock.startMain(
            duration: .fifteenMinutes,
            selection: FamilyActivitySelection(),
            screenTimeService: screenTime
        )
        store.lockURL = FileManager.default.temporaryDirectory
            .appending(path: "missing-\(UUID().uuidString)")
            .appending(path: "shields.lock")

        #expect(throws: BlockIntentError.blockFailed) {
            try performer.blockAll()
        }
        #expect(timedUnblock.isMainUnblockActive)
        #expect(store.timedUnblocks.count == 1)
    }

    @Test func blockGroupThrowsAndPreservesActiveTimerWhenLockUnavailable() throws {
        try seed()
        let group = AppGroup(name: "Social", selection: FamilyActivitySelection(), customDomains: ["example.com"])
        context.insert(group)
        try context.save()
        try timedUnblock.startGroup(
            duration: .fifteenMinutes,
            groupId: group.id,
            selection: group.selection,
            customDomains: group.customDomains,
            screenTimeService: screenTime
        )
        store.lockURL = FileManager.default.temporaryDirectory
            .appending(path: "missing-\(UUID().uuidString)")
            .appending(path: "shields.lock")

        #expect(throws: BlockIntentError.blockFailed) {
            try performer.blockGroup(id: group.id)
        }
        #expect(timedUnblock.isGroupUnblockActive(groupId: group.id))
        #expect(store.timedUnblocks.count == 1)
    }
}
