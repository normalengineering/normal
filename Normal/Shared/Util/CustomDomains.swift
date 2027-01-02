import Foundation

enum CustomDomains {
    private static func comparisonKey(_ domain: String) -> String {
        DomainNormalizer.normalize(domain) ?? domain
    }

    static func matching(_ domain: String) -> (String) -> Bool {
        let target = comparisonKey(domain)
        return { comparisonKey($0) == target }
    }

    static func subset(_ chosen: [String], of main: [String]) -> [String] {
        let allowed = Set(main.map { comparisonKey($0) })
        return chosen.filter { allowed.contains(comparisonKey($0)) }
    }

    static func selectionToSave(_ chosen: [String], main: [String], enabled: Bool) -> [String] {
        enabled ? subset(chosen, of: main) : chosen
    }

    static func needsResync(_ chosen: [String], main: [String]) -> Bool {
        subset(chosen, of: main).count != chosen.count
    }

    enum AddResult: Equatable {
        case invalid
        case duplicate(String)
        case added(String)
    }

    static func limitWarning(count: Int) -> String? {
        guard count > ScreenTimeLimits.maxBlockedItems else { return nil }
        return String(localized: "iOS can block up to \(ScreenTimeLimits.maxBlockedItems) custom domains at once. Blocking all \(count) may fail.")
    }

    static func evaluateAdd(_ raw: String, existing: [String]) -> AddResult {
        guard let domain = DomainNormalizer.normalize(raw) else { return .invalid }
        guard !existing.contains(where: matching(domain)) else { return .duplicate(domain) }
        return .added(domain)
    }
}
