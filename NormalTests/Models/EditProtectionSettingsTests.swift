import Foundation
import Testing

@testable import Normal

@MainActor
struct EditProtectionSettingsTests {
    @Test func editProtectionDefaultsToUnblockAllAndInheritsAppDefaults() {
        let settings = Settings()
        settings.defaultDuration = .thirtyMinutes
        settings.defaultKeyType = .nfc

        #expect(settings.editProtectionMode == .unblockAll)
        #expect(settings.editDurationOverride == .appDefault)
        #expect(settings.editKeyOverride == .appDefault)
        #expect(settings.resolvedEditDefaultDuration == .thirtyMinutes)
        #expect(settings.resolvedEditDefaultKeyType == .nfc)
    }

    @Test func explicitNoneOverridesAppDefaultsToAsk() {
        let settings = Settings()
        settings.defaultDuration = .oneHour
        settings.defaultKeyType = .qr

        settings.editDurationOverride = .none
        settings.editKeyOverride = .none

        #expect(settings.resolvedEditDefaultDuration == nil)
        #expect(settings.resolvedEditDefaultKeyType == nil)
    }

    @Test func explicitOverridesResolveAndDurationDropsToAskWhenRemoved() {
        let settings = Settings()
        settings.defaultDuration = .fifteenMinutes
        settings.defaultKeyType = .qr
        settings.editDurationOverride = .value(.fourHours)
        settings.editKeyOverride = .value(.location)

        #expect(settings.resolvedEditDefaultDuration == .fourHours)
        #expect(settings.resolvedEditDefaultKeyType == .location)

        settings.removeUnblockDuration(.fourHours)

        #expect(settings.resolvedEditDefaultDuration == nil)
    }

    @Test func unknownEditProtectionRawValueFailsClosedToRequireKey() {
        let settings = Settings()
        settings.editProtectionRawValue = "futureStrictMode"

        #expect(settings.editProtectionMode == .requireKey)
    }
}
