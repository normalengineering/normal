import FamilyControls
import Foundation

nonisolated struct GroupItems: Codable, Equatable {
    var selection: FamilyActivitySelection
    var domains: Set<String>

    init(_ selection: FamilyActivitySelection, customDomains: [String]) {
        self.selection = selection
        domains = Set(customDomains.compactMap(DomainNormalizer.normalize))
    }

    var isEmpty: Bool { selection.isEmpty && domains.isEmpty }

    mutating func formUnion(_ other: Self) {
        selection = selection.union(other.selection)
        domains.formUnion(other.domains)
    }

    mutating func subtract(_ other: Self) {
        selection = selection.subtracting(other.selection)
        domains.subtract(other.domains)
    }

    mutating func retain(selection: FamilyActivitySelection?, domains: Set<String>?) {
        if let selection { self.selection = self.selection.intersection(selection) }
        if let domains { self.domains.formIntersection(domains) }
    }
}

nonisolated struct GroupBlock: Codable, Equatable {
    let date: Date
    var direct: GroupItems
    var added: GroupItems?

    mutating func updateItems(_ update: (inout GroupItems) -> Void) {
        update(&direct)
        if var items = added {
            update(&items)
            added = items.isEmpty ? nil : items
        }
    }

    var isEmpty: Bool { direct.isEmpty && added == nil }
}

nonisolated extension ManualBlockState {
    mutating func blockGroup(_ id: UUID, items: GroupItems, at date: Date) {
        if groupBlocks == nil { groupBlocks = [:] }
        groupBlocks?[id] = GroupBlock(date: date, direct: items)
    }

    mutating func updateGroupItems(through cutoff: Date = .distantFuture, _ update: (inout GroupItems) -> Void) {
        groupBlocks = groupBlocks?.compactMapValues { block in
            guard block.date <= cutoff else { return block }
            var block = block
            block.updateItems(update)
            return block.isEmpty ? nil : block
        }
        if groupBlocks?.isEmpty == true { groupBlocks = nil }
    }
}
