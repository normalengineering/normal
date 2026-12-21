import Foundation
import UIKit

enum BlockActionError: LocalizedError, Equatable {
    case reconciliationFailed

    var errorDescription: String? {
        String(localized: "Couldn't update your block. Try again.")
    }
}

enum BlockActions {
    @discardableResult
    static func blockAll(
        mainSelection: SelectedApps,
        settings: Settings,
        screenTimeService: any ScreenTimeProviding,
        timedUnblockService: TimedUnblockService
    ) -> Bool {
        let blocked =
            timedUnblockService.withLock {
                guard
                    screenTimeService.blockAll(
                        selection: mainSelection.selection,
                        customDomains: settings.enableCustomDomains ? mainSelection.customDomains : [],
                        blockAllPreventsAppDelete: settings.blockAllPreventsAppDelete
                    )
                else { return false }
                if timedUnblockService.clearAll() {
                    screenTimeService.reconcile()
                }
                return true
            } ?? false
        if blocked {
            playHaptic()
        }
        return blocked
    }

    @discardableResult
    static func blockGroup(
        _ group: AppGroup,
        settings: Settings,
        screenTimeService: any ScreenTimeProviding,
        timedUnblockService: TimedUnblockService
    ) -> Bool {
        let customDomains = settings.enableCustomDomains ? group.customDomains : []
        let blocked =
            timedUnblockService.withLock {
                let hadGroupUnblock = timedUnblockService.hasGroupUnblock(groupId: group.id)
                guard screenTimeService.block(selection: group.selection, customDomains: customDomains) else {
                    return false
                }
                if hadGroupUnblock {
                    timedUnblockService.cancelGroup(groupId: group.id)
                    screenTimeService.reconcile()
                }
                return true
            } ?? false
        if blocked {
            playHaptic()
        }
        return blocked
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
                throw BlockActionError.reconciliationFailed
            }
            timing = .exact
        }
        playHaptic()
        return timing
    }

    @discardableResult
    static func emergencyUnblock(
        schedules: [BlockSchedule],
        screenTimeService: any ScreenTimeProviding,
        timedUnblockService: TimedUnblockService,
        scheduleService: ScheduleService,
        usageLimitService: UsageLimitService,
        recordUse: () -> Void = {}
    ) -> Bool {
        let cleared =
            timedUnblockService.withLock {
                guard screenTimeService.reconcile() else { return false }
                recordUse()
                timedUnblockService.discardAll()
                scheduleService.disableAll(schedules, screenTimeService: screenTimeService)
                usageLimitService.overrideToday()
                return screenTimeService.removeAllRestrictions()
            } ?? false
        if cleared {
            playHaptic()
        }
        return cleared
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
