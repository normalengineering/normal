import Foundation
import Testing

@testable import Normal

@MainActor
struct CustomWebsitesToggleTests {
    @Test func enablingWebsitesCannotEndAnAppBlockByInvalidatingASchedule() throws {
        let h = BlockingHarness(mainApps: [1])
        let work = try h.addSchedule([1], domains: ["removed.com"], from: (9, 0), minutes: 480, block: true)
        h.openApp(at: h.at(11))
        #expect(h.blocked == h.apps(1))
        #expect(!h.setCustomDomainsEnabled(true))
        #expect(!h.settings.enableCustomDomains)
        #expect(work.isEnabled)

        try h.unblockAllTimed(.thirtyMinutes)
        #expect(h.setCustomDomainsEnabled(true))
        #expect(!work.isEnabled)
        h.wake(at: h.at(11, 30))
        #expect(h.blocked.isEmpty)
        #expect(h.blockedDomains.isEmpty)
    }

    @Test func togglingWebsitesDuringLunchRestoresTheOriginalWebsiteSchedule() throws {
        let h = BlockingHarness(mainApps: [1], customDomains: ["news.com"])
        try h.addSchedule([1], domains: ["news.com"], from: (9, 0), minutes: 480, block: true)
        try h.addSchedule([1], domains: ["news.com"], from: (12, 0), minutes: 60, block: false)
        h.wake(at: h.at(12, 15))

        #expect(h.setCustomDomainsEnabled(false))
        h.openApp(at: h.at(12, 20))
        #expect(h.setCustomDomainsEnabled(true))
        h.wake(at: h.at(13))
        #expect(h.blocked == h.apps(1))
        #expect(h.blockedDomains == ["news.com"])
    }

    @Test func disablingWebsitesWithAWebsiteOnlyTimerReleasesOnlyTheOwnedRestriction() throws {
        let h = BlockingHarness(mainApps: [], customDomains: ["first.com"])
        h.settings.blockAllPreventsAppDelete = true
        h.blockAll()
        h.passTime(to: h.at(9))
        try h.unblockAllTimed(.thirtyMinutes)
        #expect(h.setCustomDomainsEnabled(false))
        #expect(!h.timedUnblock.isMainUnblockActive)
        #expect(h.setCustomDomainsEnabled(true))
        h.wake(at: h.at(9, 30))
        #expect(!h.appDeletionBlocked)
        #expect(h.blockedDomains.isEmpty)
    }

    @Test func enablingWebsitesAfterAnUpgradeDoesNotRestoreHiddenManualBlocks() throws {
        let h = BlockingHarness(mainApps: [], customDomains: ["news.com"])
        h.blockAll()
        h.passTime(to: h.at(9))
        try h.unblockAllTimed(.thirtyMinutes)
        h.settings.enableCustomDomains = false
        h.store.setCustomDomainsEnabled(false)
        h.openApp(at: h.at(10))

        #expect(h.setCustomDomainsEnabled(true))
        #expect(h.blockedDomains.isEmpty)
    }

    @Test func removingASiteDuringAnUnblockRestoresOnlyTheRemainingManualBlock() throws {
        let h = BlockingHarness(mainApps: [1], customDomains: ["news.com"])
        h.blockAll()
        try h.addSchedule([1], domains: ["news.com"], from: (12, 0), minutes: 60, block: false)
        h.wake(at: h.at(12, 15))
        #expect(h.updateMain(domains: []))
        #expect(h.blocked == h.apps(1))
        #expect(h.blockedDomains.isEmpty)
    }

    @Test func reenablingSavedWebsitesDuringABreakOnlyPassesBlockAllToNewSites() throws {
        let h = BlockingHarness(mainApps: [1], customDomains: ["news.com"])
        h.blockAll()
        h.passTime(to: h.at(8, 5))
        h.unblockGroupPermanently(h.group([], domains: ["news.com"]))
        h.passTime(to: h.at(8, 10))
        try h.unblockAllTimed(.thirtyMinutes)

        try #require(h.setCustomDomainsEnabled(false))
        try #require(h.setCustomDomainsEnabled(true))
        try #require(h.updateMain(domains: ["news.com", "new.com"]))
        h.wake(at: h.at(8, 40))
        #expect(h.blocked == h.apps(1))
        #expect(h.blockedDomains == ["new.com"])
    }

    @Test func togglingWebsitesKeepsAnExplicitUnblockUntilTheNextScheduleStart() throws {
        let h = BlockingHarness(mainApps: [1], customDomains: ["news.com"])
        try h.addSchedule([], domains: ["news.com"], from: (9, 0), minutes: 480, block: true)
        h.wake(at: h.at(11))
        try #require(h.blockedDomains == ["news.com"])
        h.unblockGroupPermanently(h.group([], domains: ["news.com"]))
        h.passTime(to: h.at(11, 5))

        try #require(h.setCustomDomainsEnabled(false))
        try #require(h.setCustomDomainsEnabled(true))
        #expect(h.blockedDomains.isEmpty)
        h.wake(at: h.at(9, dayOffset: 1))
        #expect(h.blockedDomains == ["news.com"])
    }
}
