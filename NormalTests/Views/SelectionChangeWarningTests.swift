import Testing

@testable import Normal

struct SelectionChangeWarningTests {
    @Test func noWarningWithoutGroupsOrSchedules() {
        #expect(SelectionChangeWarning(hasGroups: false, hasSchedules: false) == nil)
    }

    @Test func warnsAboutGroupsOnly() {
        #expect(SelectionChangeWarning(hasGroups: true, hasSchedules: false) == .groups)
    }

    @Test func warnsAboutSchedulesOnly() {
        #expect(SelectionChangeWarning(hasGroups: false, hasSchedules: true) == .schedules)
    }

    @Test func warnsAboutGroupsAndSchedules() {
        #expect(SelectionChangeWarning(hasGroups: true, hasSchedules: true) == .groupsAndSchedules)
    }

    @Test(arguments: [false, true])
    func verifiedWarningMentionsGroupsAndOnlySavedSchedules(hasSchedules: Bool) {
        let warning = SelectionChangeWarning.unblockOnSave(hasGroups: true, hasSchedules: hasSchedules, hasLimits: false)
        let message = warning.message.lowercased()
        #expect(message.contains("groups"))
        #expect(message.contains("schedules") == hasSchedules)
    }
}
