import Testing

@testable import Normal

struct UsageSummaryTests {
    @Test func countsEveryLimit() {
        let summary = UsageSummary(states: [.under, .warning, .reached], isPaused: false)
        #expect(summary.limitCount == 3)
    }

    @Test func limitsUnderTheirTimeAreAvailable() {
        let summary = UsageSummary(states: [.under, .under], isPaused: false)
        #expect(summary.status == .available)
    }

    @Test func anyLimitNearItsTimeIsAlmostReached() {
        let summary = UsageSummary(states: [.under, .warning], isPaused: false)
        #expect(summary.status == .warning)
    }

    @Test func reachedLimitsAreCountedAndOutrankWarnings() {
        let summary = UsageSummary(states: [.reached, .warning, .reached, .under], isPaused: false)
        #expect(summary.status == .reached(2))
    }

    @Test func anEmergencyUnblockPausesEveryLimit() {
        let summary = UsageSummary(states: [.reached, .warning], isPaused: true)
        #expect(summary.status == .paused)
    }
}
