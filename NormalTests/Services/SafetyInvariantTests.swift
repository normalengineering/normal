import Testing

@testable import Normal

@MainActor
struct SafetyInvariantTests {
    @Test func registeredKeyAlwaysSelfValidatesAcrossArbitraryPayloads() {
        let payloads = [
            "abc", "", " ", "  leading-trailing  ", "0123456789ABCDEF",
            "emoji-🔐-key", "ünïçødé", String(repeating: "x", count: 4096),
            "line\nbreak\ttab", "https://example.com/path?q=1",
        ]
        for payload in payloads {
            let key = Key(name: "k", type: .nfc, rawValue: payload)
            #expect(key.matches(unhashedId: payload))
            #expect(!key.matches(unhashedId: payload + "x"))
        }
    }
}
