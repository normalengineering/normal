import Testing

@testable import Normal

struct CustomDomainsTests {
    // MARK: - subset

    @Test func subsetKeepsOnlyMainDomainsPreservingOrder() {
        let result = CustomDomains.subset(
            ["b.com", "x.com", "www.www.news.com", "a.com"], of: ["a.com", "news.com", "b.com"]
        )
        #expect(result == ["b.com", "www.www.news.com", "a.com"])
    }

    @Test func subsetIsEmptyWhenMainIsEmpty() {
        #expect(CustomDomains.subset(["a.com"], of: []) == [])
    }

    @Test func subsetUnchangedWhenAlreadyContained() {
        #expect(CustomDomains.subset(["a.com"], of: ["a.com", "b.com"]) == ["a.com"])
    }

    // MARK: - needsResync

    @Test func needsResyncWhenChosenHasDomainNotInMain() {
        #expect(CustomDomains.needsResync(["a.com", "gone.com"], main: ["a.com"]))
    }

    @Test func noResyncWhenChosenIsSubsetOfMain() {
        #expect(!CustomDomains.needsResync(["a.com"], main: ["a.com", "b.com"]))
        #expect(!CustomDomains.needsResync([], main: ["a.com"]))
    }

    @MainActor
    @Test func anOlderWebsiteSpellingInAppSelectKeepsTheScheduleEnabled() throws {
        let h = BlockingHarness(mainApps: [], customDomains: ["www.www.news.com"])
        let schedule = try h.addSchedule([], domains: ["news.com"], from: (9, 0), minutes: 60, block: true)

        h.openApp(at: h.at(9, 5))

        #expect(schedule.isEnabled)
        #expect(h.blockedDomains == ["news.com"])
    }

    // MARK: - evaluateAdd

    @Test func evaluateAddRejectsInvalidInput() {
        #expect(CustomDomains.evaluateAdd("not a domain", existing: []) == .invalid)
    }

    @Test func evaluateAddNormalizesBeforeChecking() {
        let result = CustomDomains.evaluateAdd("https://www.Example.com/path", existing: [])
        #expect(result == .added("example.com"))
    }

    @Test(arguments: ["example.com", "www.www.example.com"])
    func evaluateAddDetectsDuplicateAfterNormalizing(existing: String) {
        let result = CustomDomains.evaluateAdd("WWW.example.com", existing: [existing])
        #expect(result == .duplicate("example.com"))
    }

    @Test func fiftyDomainsNeedNoWarning() {
        #expect(CustomDomains.limitWarning(count: 50) == nil)
    }

    @Test func addingAnotherDomainAboveFiftyOnlyWarns() {
        let existing = (0..<50).map { "d\($0).com" }
        let result = CustomDomains.evaluateAdd("new.com", existing: existing)
        #expect(result == .added("new.com"))
        #expect(CustomDomains.limitWarning(count: existing.count + 1) != nil)
    }
}
