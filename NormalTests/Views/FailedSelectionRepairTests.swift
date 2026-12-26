import FamilyControls
import Testing

@testable import Normal

@MainActor
struct FailedSelectionRepairTests {
    private let original = SelectionConstraint(
        selection: TokenFixtures.selection(apps: [1]), customDomains: [], customDomainsEnabled: true
    )

    private var repair: FailedSelectionRepair {
        FailedSelectionRepair(
            original: original, selection: TokenFixtures.selection(apps: [2, 3]),
            domains: ["news.com", "video.com"], message: "Save failed"
        )
    }

    @Test func retryKeepsOnlyItemsStillInAppSelect() throws {
        let main = SelectedApps(selection: TokenFixtures.selection(apps: [3, 4]), customDomains: ["video.com"])

        let retry = try #require(repair.restored(for: original, main: main))

        #expect(retry.selection == TokenFixtures.selection(apps: [3]))
        #expect(retry.domains == ["video.com"])
    }

    @Test(arguments: [(UInt8(5), true), (UInt8(1), false)])
    func retryDiscardsTheDraftIfItsSourceChanged(savedApp: UInt8, websitesEnabled: Bool) {
        let main = SelectedApps(selection: repair.selection, customDomains: repair.domains)
        let current = SelectionConstraint(
            selection: TokenFixtures.selection(apps: [savedApp]),
            customDomains: [], customDomainsEnabled: websitesEnabled
        )

        #expect(repair.restored(for: current, main: main) == nil)
    }
}
