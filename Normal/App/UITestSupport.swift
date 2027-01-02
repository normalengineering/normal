import FamilyControls
import Foundation
import ManagedSettings
import notify

enum UITestSupport {
    private static let arguments = ProcessInfo.processInfo.arguments

    static let isActive = arguments.contains("-uiTestMode")

    static let isUnitTestHost =
        !isActive
        && ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    static let skipOnboarding = arguments.contains("-uiTestSkipOnboarding")

    static let seedSchedule = arguments.contains("-uiTestSeedSchedule")

    static let noKeys = arguments.contains("-uiTestNoKeys")

    static let startBlocked = arguments.contains("-uiTestStartBlocked")

    static let customDomains = arguments.contains("-uiTestCustomDomains")

    static let hiddenWebsite = arguments.contains("-uiTestHiddenWebsite")

    static let crowdedSelections = arguments.contains("-uiTestCrowdedSelections")

    static let seedUsageLimit = arguments.contains("-uiTestSeedUsageLimit")

    static let seedOlderUsageLimit = arguments.contains("-uiTestSeedOlderUsageLimit")

    static let usageMinutesToday: Int? = value(after: "-uiTestUsageMinutesToday").flatMap(Int.init)

    static let crowdedDomains = [
        "apple.com", "bbc.com", "cnn.com", "dropbox.com", "espn.com",
        "figma.com", "github.com", "hulu.com", "imdb.com",
    ]

    static let websitesOnly = arguments.contains("-uiTestWebsitesOnly")

    static let emptySelection = arguments.contains("-uiTestEmptySelection")

    static let timedUnblockFails = arguments.contains("-uiTestTimedUnblockFails")

    static let timerLimitReached = arguments.contains("-uiTestTimerLimitReached")

    static let slowScan = arguments.contains("-uiTestSlowScan")

    static let seedGroupKey = arguments.contains("-uiTestSeedGroupKey")

    static let seedLocationKey = arguments.contains("-uiTestSeedLocationKey")

    static let locationKeyFarAway = arguments.contains("-uiTestLocationKeyFarAway")

    static let seedGroupID = UUID(uuidString: "6E0A1C9B-2D4F-4B7A-9C3E-5F8D1A2B3C4D")!

    static let skipBypassConfirm = arguments.contains("-uiTestSkipBypassConfirm")

    static let unblockDurationSeconds: [Int]? = value(after: "-uiTestUnblockDurations")?
        .split(separator: ",")
        .compactMap { Int($0) }

    static let defaultDurationSeconds: Int? = value(after: "-uiTestDefaultDuration").flatMap(Int.init)

    static let editProtectionMode: EditProtectionMode? = value(after: "-uiTestEditProtection")
        .flatMap(EditProtectionMode.init(rawValue:))

    static let stubScanValue = "UITEST-SCAN-VALUE"

    private static let largeSelection = arguments.contains("-uiTestLargeSelection")
    static let mainSelection = selection(apps: largeSelection ? Array(1...25) : websitesOnly ? [] : [1, 2, 3])
    static let savedSelection = arguments.contains("-uiTestReplacedSelection") ? selection(apps: [4]) : mainSelection

    static let savedDomains = hiddenWebsite ? ["news.com"] : (crowdedSelections ? crowdedDomains : [])

    static let mainCustomDomains = websitesOnly ? ["example.com"] : (crowdedSelections ? crowdedDomains : [])

    static let usageLimitSelection = selection(apps: largeSelection ? Array(26...51) : Array(1...8))

    static let groupSelection = selection(apps: [1])

    static var lockURL: URL {
        guard let request = value(after: "-uiTestRestoreStorage") else {
            return URL.temporaryDirectory.appending(path: "uitest-shields.lock")
        }
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        var token: Int32 = 0
        notify_register_dispatch(request, &token, .main) { token in
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            notify_cancel(token)
        }
        return directory.appending(path: "shields.lock")
    }

    static func preparePendingBlock(in store: SharedStore) {
        guard let name = value(after: "-uiTestPendingBlock") else { return }
        var token: Int32 = 0
        notify_register_dispatch(name, &token, .main) { token in
            MainActor.assumeIsolated {
                var state = ManualBlockState()
                state.blockAll(savedSelection, customDomains: mainCustomDomains, at: .now)
                store.saveManualBlockState(state)
                notify_cancel(token)
                notify_post(name + ".ready")
            }
        }
    }

    private static func selection(apps: [UInt8]) -> FamilyActivitySelection {
        var selection = FamilyActivitySelection()
        selection.applicationTokens = Set(
            apps.compactMap { id in
                let json = #"{"data":"\#(Data([id]).base64EncodedString())"}"#
                return try? JSONDecoder().decode(ApplicationToken.self, from: Data(json.utf8))
            })
        return selection
    }

    private static func value(after flag: String) -> String? {
        guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1) else { return nil }
        return arguments[index + 1]
    }
}
