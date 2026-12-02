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

    @Test func warnsAboutUnblockingActiveShieldsAcrossAllCombinations() {
        let none = SelectionChangeWarning(hasGroups: false, hasSchedules: false, unblocksActiveShields: true)
        let groups = SelectionChangeWarning(hasGroups: true, hasSchedules: false, unblocksActiveShields: true)
        let schedules = SelectionChangeWarning(hasGroups: false, hasSchedules: true, unblocksActiveShields: true)
        let both = SelectionChangeWarning(hasGroups: true, hasSchedules: true, unblocksActiveShields: true)

        #expect(none == .unblockAll)
        #expect(groups == .unblockAllAndGroups)
        #expect(schedules == .unblockAllAndSchedules)
        #expect(both == .unblockAllAndGroupsAndSchedules)
        #expect(none?.unblocksActiveShields == true)
        #expect(SelectionChangeWarning.groups.unblocksActiveShields == false)
    }
}
