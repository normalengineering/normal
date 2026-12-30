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
        case added(String, overLimit: Bool)
    }

    static func evaluateAdd(_ raw: String, existing: [String], otherItemCount: Int) -> AddResult {
        guard let domain = DomainNormalizer.normalize(raw) else { return .invalid }
        guard !existing.contains(where: matching(domain)) else { return .duplicate(domain) }
        let totalAfterAdd = otherItemCount + existing.count + 1
        return .added(domain, overLimit: totalAfterAdd >= ScreenTimeLimits.maxBlockedItems)
    }
}
