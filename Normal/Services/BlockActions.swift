import Foundation
import SwiftData
import UIKit

enum BlockActionError: LocalizedError, Equatable {
    case reconciliationFailed

    var errorDescription: String? {
        String(localized: "Couldn't start the unblock. Try again.")
    }
}

enum BlockActions {
    static func blockAll(
        mainSelection: SelectedApps,
        settings: Settings,
        screenTimeService: any ScreenTimeProviding,
        timedUnblockService: TimedUnblockService
    ) -> Bool {
        let stoppedActivities: [String]? = timedUnblockService.withRecoveredState {
            let previousStored = timedUnblockService.clearStoredTimers()
            _ = screenTimeService.blockAll(
                selection: mainSelection.selection,
                customDomains: settings.enableCustomDomains ? mainSelection.customDomains : [],
                blockAllPreventsAppDelete: settings.blockAllPreventsAppDelete
            )
            return previousStored
        }
        guard let stoppedActivities else { return false }
        timedUnblockService.stopMonitoring(activityNames: stoppedActivities)
        playHaptic()
        return true
    }

    static func blockGroup(
        _ group: AppGroup,
        in main: SelectionConstraint,
        screenTimeService: any ScreenTimeProviding,
        timedUnblockService: TimedUnblockService
    ) throws {
        let stoppedActivity: String?? = try timedUnblockService.withRecoveredState {
            if let error = main.blockingError(for: group) { throw error }
            let domains = main.customDomainsEnabled ? group.customDomains : []
            if timedUnblockService.sharedStore.loadManualBlockState() == nil, !screenTimeService.reconcile() {
                throw BlockIntentError.blockFailed
            }
            let canceled = timedUnblockService.clearStoredGroupTimer(groupId: group.id)
            guard screenTimeService.block(groupID: group.id, selection: group.selection, customDomains: domains) else {
                throw BlockIntentError.blockFailed
            }
            return canceled
        }
        guard let stoppedActivity else { throw BlockIntentError.blockFailed }
        if let stoppedActivity {
            timedUnblockService.stopMonitoring(activityNames: [stoppedActivity])
        }
        playHaptic()
    }

    @discardableResult
    static func unblock(
        _ grant: UnblockGrant,
        for length: UnblockLength,
        settings: Settings,
        screenTimeService: any ScreenTimeProviding,
        timedUnblockService: TimedUnblockService
    ) throws -> UnblockTiming {
        let timing: UnblockTiming
        switch length {
        case .timed(let duration):
            timing = try timedUnblockService.start(
                grant,
                duration: duration,
                settings: settings,
                screenTimeService: screenTimeService
            )
        case .permanent:
            let stoppedActivities: [String]? =
                timedUnblockService.withRecoveredState {
                    guard screenTimeService.unblockPermanently(grant, settings: settings) else {
                        return nil
                    }
                    if let group = grant.target.group {
                        return timedUnblockService.clearGroupTimersAfterRelease(of: group.id)
                    }
                    return timedUnblockService.clearStoredTimers()
                } ?? nil
            guard let stoppedActivities else {
                throw BlockActionError.reconciliationFailed
            }
            timedUnblockService.stopMonitoring(activityNames: stoppedActivities)
            timing = .exact
        }
        playHaptic()
        return timing
    }

    static func createGroup(
        _ group: AppGroup,
        keys: [Key],
        in container: ModelContainer,
        customDomainsEnabled: Bool,
        timedUnblockService: TimedUnblockService,
        screenTimeService: any ScreenTimeProviding,
        hasEditAccess: () -> Bool
    ) -> Bool {
        var isSaved = false
        _ = timedUnblockService.updateGroupSelection(
            groupId: group.id,
            selection: group.selection,
            customDomains: group.customDomains,
            customDomainsEnabled: customDomainsEnabled,
            replacing: GroupItems(group.selection, customDomains: group.customDomains),
            screenTimeService: screenTimeService,
            hasEditAccess: hasEditAccess,
            commit: {
                let writer = ModelContext(container, isAutosaveEnabled: false)
                writer.insert(group)
                for key in keys { writer.insert(Key(copying: key)) }
                try writer.save()
                isSaved = true
            }
        )
        return isSaved
    }

    static func saveGroupSelection(
        _ items: SelectionConstraint,
        for group: AppGroup,
        timedUnblockService: TimedUnblockService,
        screenTimeService: any ScreenTimeProviding,
        hasEditAccess: () -> Bool
    ) -> Bool {
        timedUnblockService.updateGroupSelection(
            groupId: group.id,
            selection: items.selection,
            customDomains: items.customDomains,
            customDomainsEnabled: items.customDomainsEnabled,
            replacing: GroupItems(group.selection, customDomains: group.customDomains),
            screenTimeService: screenTimeService,
            hasEditAccess: hasEditAccess,
            commit: {
                let original = (group.selection, group.customDomains, group.lastUpdated)
                group.selection = items.selection
                group.customDomains = items.customDomains
                group.lastUpdated = .now
                do {
                    try group.modelContext?.save()
                } catch {
                    (group.selection, group.customDomains, group.lastUpdated) = original
                    throw error
                }
            }
        )
    }

    static func deleteGroup(
        _ group: AppGroup,
        from context: ModelContext,
        timedUnblockService: TimedUnblockService,
        screenTimeService: any ScreenTimeProviding,
        hasEditAccess: () -> Bool
    ) -> Bool {
        timedUnblockService.cancelGroup(
            groupId: group.id,
            screenTimeService: screenTimeService,
            hasEditAccess: hasEditAccess,
            commit: { try group.deleteCascading(from: context) }
        )
    }

    static func unblockOrphanedShields(
        proof: KeyProof,
        settings: Settings,
        screenTimeService: any ScreenTimeProviding,
        timedUnblockService: TimedUnblockService
    ) throws {
        guard proof.coversAllApps else { return }
        let stoppedActivities: [String]? = try timedUnblockService.withRecoveredState {
            guard screenTimeService.unblockAll(blockAllPreventsAppDelete: settings.blockAllPreventsAppDelete) else {
                throw BlockActionError.reconciliationFailed
            }
            return timedUnblockService.clearStoredTimers()
        }
        guard let stoppedActivities else {
            throw BlockActionError.reconciliationFailed
        }
        timedUnblockService.stopMonitoring(activityNames: stoppedActivities)
        playHaptic()
    }

    static func unblockEditing(
        for length: UnblockLength,
        grant: EditUnblockGrant,
        editSessionService: EditSessionService
    ) {
        editSessionService.unblock(for: length, grant: grant)
        playHaptic()
    }

    static func blockEditing(editSessionService: EditSessionService) {
        editSessionService.block()
        playHaptic()
    }

    static func emergencyUnblock(
        schedules: [BlockSchedule],
        screenTimeService: any ScreenTimeProviding,
        timedUnblockService: TimedUnblockService,
        scheduleService: ScheduleService,
        usageLimitService: UsageLimitService,
        recordUse: () -> Void
    ) -> Bool {
        var stopped: [String] = []
        let cleared: Void? = try? timedUnblockService.withLock {
            guard scheduleService.recoverPendingEdits(screenTimeService: screenTimeService, repairStaleSchedules: false) else {
                throw ScheduleRegistrationError.storageUnavailable
            }
            try scheduleService.pendingEdits?.recoverSelection(
                screenTime: screenTimeService, timers: timedUnblockService, scheduleService: scheduleService, stopped: &stopped
            )
            try scheduleService.disableAllStored(schedules)
            recordUse()
            stopped += timedUnblockService.clearStoredTimers()
            usageLimitService.overrideToday()
            _ = screenTimeService.removeAllRestrictions()
        }
        if cleared != nil || !stopped.isEmpty { timedUnblockService.stopMonitoring(activityNames: stopped) }
        guard cleared != nil else { return false }
        scheduleService.stopAllMonitoring(schedules)
        playHaptic()
        return true
    }

    private static func playHaptic() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    static func validate(
        isAuthorized: Bool,
        hasCompletedOnboarding: Bool,
        keys: [Key],
        availableKeyTypes: [KeyType]? = nil
    ) throws {
        try validateSetup(isAuthorized: isAuthorized, hasCompletedOnboarding: hasCompletedOnboarding)
        guard Key.hasUsableGlobalKey(in: keys, availableKeyTypes: availableKeyTypes) else {
            throw BlockIntentError.noGlobalKey
        }
    }

    static func validateSetup(isAuthorized: Bool, hasCompletedOnboarding: Bool) throws {
        guard hasCompletedOnboarding else { throw BlockIntentError.setupIncomplete }
        guard isAuthorized else { throw BlockIntentError.screenTimeNotAuthorized }
    }
}
