import FamilyControls
import Foundation
import SwiftData
import UIKit

enum BlockActions {
    static func blockAll(
        mainSelection: SelectedApps,
        settings: Settings,
        screenTimeService: any ScreenTimeProviding,
        timedUnblockService: TimedUnblockService
    ) {
        timedUnblockService.clearAll()
        screenTimeService.blockAll(
            selection: mainSelection.selection,
            customDomains: settings.enableCustomDomains ? mainSelection.customDomains : [],
            blockAllPreventsAppDelete: settings.blockAllPreventsAppDelete
        )
        playHaptic()
    }

    static func blockGroup(
        _ group: AppGroup,
        settings: Settings,
        screenTimeService: any ScreenTimeProviding,
        timedUnblockService: TimedUnblockService
    ) {
        let customDomains = settings.enableCustomDomains ? group.customDomains : []
        if timedUnblockService.isGroupUnblockActive(groupId: group.id) {
            timedUnblockService.cancelGroup(groupId: group.id)
        }
        screenTimeService.block(selection: group.selection, customDomains: customDomains)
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
            guard screenTimeService.unblockPermanently(grant, settings: settings) else {
                throw TimedUnblockStorageError.unavailable
            }
            if grant.target.group == nil {
                timedUnblockService.clearAll()
            } else if let group = grant.target.group, timedUnblockService.isGroupUnblockActive(groupId: group.id) {
                timedUnblockService.cancelGroup(groupId: group.id)
            }
            timing = .exact
        }
        playHaptic()
        return timing
    }

    static func unblockOrphanedShields(
        proof: KeyProof,
        settings: Settings,
        screenTimeService: any ScreenTimeProviding,
        timedUnblockService: TimedUnblockService
    ) throws {
        guard proof.coversAllApps else { return }
        guard screenTimeService.unblockAll(blockAllPreventsAppDelete: settings.blockAllPreventsAppDelete) else {
            throw TimedUnblockStorageError.unavailable
        }
        timedUnblockService.clearAll()
        playHaptic()
    }

    @discardableResult
    static func unblockForAppSelectionEdit(
        editAccess: EditProtectionState,
        settings: Settings,
        screenTimeService: any ScreenTimeProviding,
        timedUnblockService: TimedUnblockService
    ) throws -> Bool {
        guard case .sessionActive = editAccess else { return false }
        guard screenTimeService.unblockAll(blockAllPreventsAppDelete: settings.blockAllPreventsAppDelete) else {
            throw TimedUnblockStorageError.unavailable
        }
        timedUnblockService.clearAll()
        playHaptic()
        return true
    }

    @discardableResult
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
        let constraint = SelectionConstraint(
            selection: newSelection,
            customDomains: newCustomDomains,
            customDomainsEnabled: settings.enableCustomDomains
        )
        let effectiveNewDomains = constraint.effectiveCustomDomains
        let effectiveOldDomains = settings.enableCustomDomains ? oldCustomDomains : []
        let confirmedRemovals = oldSelection.confirmedRemovals(movingTo: newSelection)
        let becameEmpty = newSelection.isEmpty && effectiveNewDomains.isEmpty
        let schedulePlan = scheduleService.prepareConstrainedSync(
            schedules,
            constrainedTo: constraint,
            confirmedRemovals: confirmedRemovals
        )
        if timedUnblockService.isMainUnblockActive {
            guard
                timedUnblockService.updateMainSelection(
                    newSelection,
                    customDomains: effectiveNewDomains,
                    from: oldSelection,
                    previousCustomDomains: effectiveOldDomains,
                    screenTimeService: screenTimeService,
                    preservingPermanentSchedules: schedulePlan.schedulesToPreserve,
                    at: schedulePlan.now,
                    beforeRetiringOnEmpty: {
                        scheduleService.commitConstrainedSync(schedulePlan)
                    }
                )
            else { return false }
            if !becameEmpty {
                let changedGroupTimers = timedUnblockService.pruneGroupUnblocks(
                    removing: confirmedRemovals,
                    keeping: newSelection,
                    customDomains: effectiveNewDomains
                )
                scheduleService.commitConstrainedSync(schedulePlan)
                if changedGroupTimers || schedulePlan.hasChanges {
                    screenTimeService.reconcile()
                }
            }
            return true
        } else {
            guard
                screenTimeService.unblockRemovedFromMain(
                    from: oldSelection,
                    customDomains: effectiveOldDomains,
                    to: newSelection,
                    customDomains: effectiveNewDomains,
                    clearAppDeletion: becameEmpty,
                    appDeletionCutoff: nil,
                    preservingPermanentSchedules: schedulePlan.schedulesToPreserve,
                    at: schedulePlan.now
                )
            else { return false }
            scheduleService.commitConstrainedSync(schedulePlan)
            let changedGroupTimers: Bool
            if becameEmpty {
                changedGroupTimers = !timedUnblockService.activeUnblocks.isEmpty
                timedUnblockService.clearAll()
            } else {
                changedGroupTimers = timedUnblockService.pruneGroupUnblocks(
                    removing: confirmedRemovals,
                    keeping: newSelection,
                    customDomains: effectiveNewDomains
                )
            }
            if changedGroupTimers || schedulePlan.hasChanges {
                screenTimeService.reconcile()
            }
            return true
        }
    }

    @discardableResult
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
        if enabled {
            let schedulePlan = scheduleService.prepareConstrainedSync(
                schedules,
                constrainedTo: mainSelection?.effectiveConstraint(customDomainsEnabled: true)
            )
            scheduleService.mirrorCustomDomainsEnabled(true)
            guard
                screenTimeService.reconcile(
                    preservingPermanentSchedules: schedulePlan.schedulesToPreserve,
                    at: schedulePlan.now
                )
            else {
                scheduleService.mirrorCustomDomainsEnabled(previousEnabled)
                return false
            }
            settings.enableCustomDomains = true
            scheduleService.commitConstrainedSync(schedulePlan)
            if schedulePlan.hasChanges {
                screenTimeService.reconcile()
            }
            return true
        }
        let schedulePlan = scheduleService.prepareConstrainedSync(
            schedules,
            constrainedTo: mainSelection?.effectiveConstraint(customDomainsEnabled: false)
        )
        scheduleService.mirrorCustomDomainsEnabled(false)
        let mainHasNoApps = mainSelection?.selection.isEmpty ?? true
        let cleared = timedUnblockService.handleCustomDomainsDisabled(
            clearAppDeletionWhenNoMainTimer: mainHasNoApps,
            screenTimeService: screenTimeService,
            preservingPermanentSchedules: schedulePlan.schedulesToPreserve,
            at: schedulePlan.now,
            beforeRetiringMainTimer: {
                scheduleService.commitConstrainedSync(schedulePlan)
            }
        )
        guard cleared else {
            scheduleService.mirrorCustomDomainsEnabled(previousEnabled)
            return false
        }
        settings.enableCustomDomains = false
        if schedulePlan.hasChanges {
            screenTimeService.reconcile()
        }
        return true
    }

    static func deleteGroup(
        _ group: AppGroup,
        keys: [Key],
        from context: ModelContext,
        timedUnblockService: TimedUnblockService,
        screenTimeService: any ScreenTimeProviding
    ) {
        let hadTimedUnblock = timedUnblockService.isGroupUnblockActive(groupId: group.id)
        group.deleteCascading(keys: keys, from: context)
        if hadTimedUnblock {
            timedUnblockService.cancelGroup(groupId: group.id, screenTimeService: screenTimeService)
        }
    }

    static func emergencyUnblock(
        schedules: [BlockSchedule],
        screenTimeService: any ScreenTimeProviding,
        timedUnblockService: TimedUnblockService,
        scheduleService: ScheduleService,
        usageLimitService: UsageLimitService,
        editSessionService: EditSessionService? = nil
    ) {
        timedUnblockService.discardAll()
        scheduleService.disableAll(schedules, screenTimeService: screenTimeService)
        usageLimitService.overrideToday()
        screenTimeService.removeAllRestrictions()
        editSessionService?.grantEmergencyAccess()
        playHaptic()
    }

    private static func playHaptic() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    static func validate(isAuthorized: Bool, hasCompletedOnboarding: Bool, keys: [Key], groupID: UUID? = nil) throws {
        try validateSetup(isAuthorized: isAuthorized, hasCompletedOnboarding: hasCompletedOnboarding)
        guard !Key.scoped(keys, toGroup: groupID).isEmpty else { throw BlockIntentError.noGlobalKey }
    }

    static func validateSetup(isAuthorized: Bool, hasCompletedOnboarding: Bool) throws {
        guard hasCompletedOnboarding else { throw BlockIntentError.setupIncomplete }
        guard isAuthorized else { throw BlockIntentError.screenTimeNotAuthorized }
    }
}
