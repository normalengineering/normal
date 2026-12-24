import FamilyControls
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
        let stoppedActivities: [String]? = timedUnblockService.withLock {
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
        settings: Settings,
        screenTimeService: any ScreenTimeProviding,
        timedUnblockService: TimedUnblockService
    ) -> Bool {
        let customDomains = settings.enableCustomDomains ? group.customDomains : []
        let stoppedActivity: String?? = timedUnblockService.withLock {
            let canceledActivity = timedUnblockService.clearStoredGroupTimer(groupId: group.id)
            _ = screenTimeService.block(selection: group.selection, customDomains: customDomains)
            return canceledActivity
        }
        guard let stoppedActivity else { return false }
        if let stoppedActivity {
            timedUnblockService.stopMonitoring(activityNames: [stoppedActivity])
        }
        playHaptic()
        return true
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
                timedUnblockService.withLock {
                    guard screenTimeService.unblockPermanently(grant, settings: settings) else {
                        return nil
                    }
                    if let group = grant.target.group {
                        return timedUnblockService.clearStoredGroupTimer(groupId: group.id).map { [$0] } ?? []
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

    static func deleteGroup(
        _ group: AppGroup,
        keys: [Key],
        from context: ModelContext,
        timedUnblockService: TimedUnblockService,
        screenTimeService: any ScreenTimeProviding
    ) -> Bool {
        guard timedUnblockService.cancelGroup(groupId: group.id, screenTimeService: screenTimeService) else {
            return false
        }
        group.deleteCascading(keys: keys, from: context)
        return true
    }

    static func unblockOrphanedShields(
        proof: KeyProof,
        settings: Settings,
        screenTimeService: any ScreenTimeProviding,
        timedUnblockService: TimedUnblockService
    ) throws {
        guard proof.coversAllApps else { return }
        let stoppedActivities: [String]? = timedUnblockService.withLock {
            let timerNames = timedUnblockService.clearStoredTimers()
            _ = screenTimeService.unblockAll(blockAllPreventsAppDelete: settings.blockAllPreventsAppDelete)
            return timerNames
        }
        guard let stoppedActivities else {
            throw BlockActionError.reconciliationFailed
        }
        timedUnblockService.stopMonitoring(activityNames: stoppedActivities)
        playHaptic()
    }

    static func updateMainSelection(
        from oldSelection: FamilyActivitySelection,
        oldCustomDomains: [String],
        to newSelection: FamilyActivitySelection,
        newCustomDomains: [String],
        schedules: [BlockSchedule],
        settings: Settings,
        screenTimeService: any ScreenTimeProviding,
        timedUnblockService: TimedUnblockService,
        scheduleService: ScheduleService
    ) -> Bool {
        applyMainSelection(
            from: SelectionConstraint(
                selection: oldSelection,
                customDomains: oldCustomDomains,
                customDomainsEnabled: settings.enableCustomDomains
            ),
            to: SelectionConstraint(
                selection: newSelection,
                customDomains: newCustomDomains,
                customDomainsEnabled: settings.enableCustomDomains
            ),
            schedules: schedules,
            screenTimeService: screenTimeService,
            timedUnblockService: timedUnblockService,
            scheduleService: scheduleService
        )
    }

    static func setCustomDomainsEnabled(
        _ enabled: Bool,
        settings: Settings,
        schedules: [BlockSchedule],
        mainSelection: SelectedApps?,
        screenTimeService: any ScreenTimeProviding,
        timedUnblockService: TimedUnblockService,
        scheduleService: ScheduleService
    ) -> Bool {
        let previousEnabled = settings.enableCustomDomains
        let oldConstraint =
            mainSelection?.effectiveConstraint(customDomainsEnabled: previousEnabled)
            ?? SelectionConstraint(
                selection: FamilyActivitySelection(),
                customDomains: [],
                customDomainsEnabled: previousEnabled
            )
        let newConstraint =
            mainSelection?.effectiveConstraint(customDomainsEnabled: enabled)
            ?? SelectionConstraint(
                selection: FamilyActivitySelection(),
                customDomains: [],
                customDomainsEnabled: enabled
            )
        guard
            applyMainSelection(
                from: oldConstraint,
                to: newConstraint,
                schedules: schedules,
                screenTimeService: screenTimeService,
                timedUnblockService: timedUnblockService,
                scheduleService: scheduleService,
                mirrorCustomDomainsEnabled: (previous: previousEnabled, next: enabled)
            )
        else { return false }
        settings.enableCustomDomains = enabled
        return true
    }

    private static func applyMainSelection(
        from oldConstraint: SelectionConstraint,
        to newConstraint: SelectionConstraint,
        schedules: [BlockSchedule],
        screenTimeService: any ScreenTimeProviding,
        timedUnblockService: TimedUnblockService,
        scheduleService: ScheduleService,
        mirrorCustomDomainsEnabled: (previous: Bool, next: Bool)? = nil
    ) -> Bool {
        guard let newSelectionData = try? newConstraint.selection.toData() else { return false }
        let confirmedRemovals = oldConstraint.selection.confirmedRemovals(movingTo: newConstraint.selection)
        let becameEmpty = newConstraint.selection.isEmpty && newConstraint.effectiveCustomDomains.isEmpty

        let stoppedActivities: [String]? =
            timedUnblockService.withLock { () -> [String]? in
                let schedulePlan = scheduleService.prepareConstrainedSync(
                    schedules,
                    constrainedTo: newConstraint,
                    confirmedRemovals: confirmedRemovals
                )
                let activeMainTimer = timedUnblockService.activeStoredMainTimer(at: schedulePlan.now)
                guard
                    screenTimeService.updateMainList(
                        from: oldConstraint,
                        to: newConstraint,
                        mainUnblockStart: activeMainTimer?.effectiveStartDate,
                        liftsAppDeletion: becameEmpty && activeMainTimer != nil,
                        preservingSchedules: schedulePlan.schedulesToPreserve,
                        at: schedulePlan.now
                    )
                else { return nil }

                scheduleService.commitConstrainedSync(schedulePlan)

                let stopped: [String]
                let changedTimers: Bool
                if becameEmpty {
                    stopped = timedUnblockService.clearStoredTimers()
                    changedTimers = !stopped.isEmpty
                } else {
                    if let activeMainTimer {
                        timedUnblockService.persistMainSelection(
                            selectionData: newSelectionData,
                            customDomains: newConstraint.effectiveCustomDomains,
                            matching: activeMainTimer
                        )
                    }
                    let prune = timedUnblockService.pruneStoredGroupUnblocks(
                        removing: confirmedRemovals,
                        constrainedTo: newConstraint,
                        at: schedulePlan.now
                    )
                    stopped = prune.stoppedActivities
                    changedTimers = prune.changed
                }

                if let mirrorCustomDomainsEnabled {
                    scheduleService.mirrorCustomDomainsEnabled(mirrorCustomDomainsEnabled.next)
                }
                if changedTimers || schedulePlan.hasChanges || mirrorCustomDomainsEnabled != nil {
                    guard screenTimeService.reconcile(at: schedulePlan.now) else {
                        if let mirrorCustomDomainsEnabled {
                            scheduleService.mirrorCustomDomainsEnabled(mirrorCustomDomainsEnabled.previous)
                        }
                        return nil
                    }
                }
                return stopped
            } ?? nil
        guard let stoppedActivities else { return false }
        if !stoppedActivities.isEmpty {
            timedUnblockService.stopMonitoring(activityNames: stoppedActivities)
        }
        return true
    }

    static func emergencyUnblock(
        schedules: [BlockSchedule],
        screenTimeService: any ScreenTimeProviding,
        timedUnblockService: TimedUnblockService,
        scheduleService: ScheduleService,
        usageLimitService: UsageLimitService,
        recordUse: () -> Void
    ) -> Bool {
        let stoppedTimers: [String]? = timedUnblockService.withLock {
            recordUse()
            let timerNames = timedUnblockService.clearStoredTimers()
            scheduleService.disableAllStored(schedules)
            usageLimitService.overrideToday()
            _ = screenTimeService.removeAllRestrictions()
            return timerNames
        }
        guard let stoppedTimers else { return false }
        timedUnblockService.stopMonitoring(activityNames: stoppedTimers)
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
