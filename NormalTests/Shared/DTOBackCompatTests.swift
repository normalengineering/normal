import Foundation
import ManagedSettings
import Testing

@testable import Normal

struct DTOBackCompatTests {
    /// Mirrors the pre-customDomains shape of TimedUnblockDTO.
    private struct LegacyTimedUnblockDTO: Codable {
        let id: String
        let selectionData: Data
        let endDate: Date
        let activityName: String
        let isGroupUnblock: Bool
        let blockAllPreventsAppDelete: Bool?
    }

    /// Mirrors the pre-customDomains shape of ScheduleDTO.
    private struct LegacyScheduleDTO: Codable {
        let id: UUID
        let name: String
        let selectionData: Data
        let startHour: Int
        let startMinute: Int
        let durationMinutes: Int
        let weekdays: Set<Int>
        let shouldBlock: Bool
        let isTimed: Bool
    }

    private struct Version15ScheduleDTO: Codable {
        let id: UUID
        let name: String
        let selectionData: Data
        let startHour: Int
        let startMinute: Int
        let durationMinutes: Int
        let weekdays: Set<Int>
        let shouldBlock: Bool
        let isTimed: Bool
        let encodedCustomDomains: [String]?
    }

    @Test func scheduleDTODecodesVersion15BlobWithoutEnabledOrActivation() throws {
        let legacy = Version15ScheduleDTO(
            id: UUID(), name: "Mail", selectionData: Data(),
            startHour: 12, startMinute: 0, durationMinutes: 180, weekdays: [1, 2],
            shouldBlock: false, isTimed: true, encodedCustomDomains: ["a.com"]
        )
        let blob = try PropertyListEncoder().encode([legacy])

        let decoded = try #require(try PropertyListDecoder().decode([ScheduleDTO].self, from: blob).first)
        #expect(decoded.isEnabled == nil)
        #expect(decoded.activatedAt == nil)
        #expect(decoded.startsAfter == nil)
        #expect(decoded.customDomains == ["a.com"])
        #expect(decoded.isEffectivelyEnabled(monitoredActivities: [SharedConstants.scheduleActivityName(for: legacy.id)]))
        #expect(!decoded.isEffectivelyEnabled(monitoredActivities: []))
    }

    @Test func scheduleDTORoundTripsEnabledAndActivation() throws {
        let activated = Date(timeIntervalSince1970: 900)
        let dto = ScheduleDTO(
            id: UUID(), name: "S", selectionData: Data(),
            startHour: 9, startMinute: 0, durationMinutes: 60, weekdays: [2],
            shouldBlock: true, isTimed: true, isEnabled: false, activatedAt: activated
        )
        let decoded = try PropertyListDecoder().decode(ScheduleDTO.self, from: PropertyListEncoder().encode(dto))
        #expect(decoded.isEnabled == false)
        #expect(decoded.activatedAt == activated)
        #expect(!decoded.isEffectivelyEnabled(monitoredActivities: [SharedConstants.scheduleActivityName(for: dto.id)]))
    }

    @Test func timedUnblockDTODecodesLegacyBlobWithoutCustomDomains() throws {
        let legacy = LegacyTimedUnblockDTO(
            id: "main",
            selectionData: Data(),
            endDate: Date(timeIntervalSince1970: 1000),
            activityName: "timedUnblock_main",
            isGroupUnblock: false,
            blockAllPreventsAppDelete: true
        )
        let blob = try PropertyListEncoder().encode(legacy)

        let decoded = try PropertyListDecoder().decode(TimedUnblockDTO.self, from: blob)
        #expect(decoded.id == "main")
        #expect(decoded.customDomains == [], "Absent key decodes to an empty list")
        #expect(decoded.startDate == nil, "Unblocks persisted before startDate still decode")
    }

    @Test func timedUnblockDTORoundTripsStartDate() throws {
        let start = Date(timeIntervalSince1970: 500)
        let dto = TimedUnblockDTO(
            id: "main",
            selectionData: Data(),
            endDate: Date(timeIntervalSince1970: 1000),
            activityName: "timedUnblock_main",
            isGroupUnblock: false,
            startDate: start
        )
        let blob = try PropertyListEncoder().encode(dto)
        let decoded = try PropertyListDecoder().decode(TimedUnblockDTO.self, from: blob)
        #expect(decoded.startDate == start)
    }

    @Test func scheduleDTODecodesLegacyBlobWithoutCustomDomains() throws {
        let legacy = LegacyScheduleDTO(
            id: UUID(),
            name: "Work",
            selectionData: Data(),
            startHour: 9,
            startMinute: 0,
            durationMinutes: 60,
            weekdays: [2, 3, 4],
            shouldBlock: true,
            isTimed: false
        )
        let blob = try PropertyListEncoder().encode(legacy)

        let decoded = try PropertyListDecoder().decode(ScheduleDTO.self, from: blob)
        #expect(decoded.name == "Work")
        #expect(decoded.customDomains == [], "Absent key decodes to an empty list")
    }

    private struct LegacyManualLayer<Token: Codable>: Codable {
        struct StoredEntry: Codable {
            let token: Token
            let entry: ManualEntry
        }

        let baseline: ManualEntry
        let entries: [StoredEntry]
    }

    @Test func manualLayerDecodesLegacyBlobWithoutScheduleEntriesAndRoundTripsPopulatedEntries() throws {
        let date = Date(timeIntervalSince1970: 1_000)
        let legacy = LegacyManualLayer(
            baseline: ManualEntry(isBlocked: false, date: .distantPast),
            entries: [.init(token: "reddit.com", entry: ManualEntry(isBlocked: true, date: date))]
        )
        let blob = try PropertyListEncoder().encode(legacy)

        let decoded = try PropertyListDecoder().decode(ManualLayer<String>.self, from: blob)
        #expect(decoded.entries == ["reddit.com": ManualEntry(isBlocked: true, date: date)])
        #expect(decoded.scheduleEntries.isEmpty)

        var populated = decoded
        populated.setScheduleIfNewer(ManualEntry(isBlocked: true, date: date), for: ["news.com"])
        let preserved = ManualEntry(isBlocked: false, date: date.addingTimeInterval(60), scheduleID: UUID())
        populated.setScheduleIfNewer(preserved, for: ["news.com"])
        let roundTripped = try PropertyListDecoder().decode(
            ManualLayer<String>.self,
            from: PropertyListEncoder().encode(populated)
        )
        #expect(roundTripped == populated)
    }

    private struct LegacyManualBlockState: Codable {
        let applications: ManualLayer<ApplicationToken>
        let webDomains: ManualLayer<WebDomainToken>
        let categories: ManualLayer<ActivityCategoryToken>
        let customDomains: ManualLayer<String>
        let appDeletionBlocked: ManualEntry?
        let migratedAt: Date?
    }

    @Test func manualBlockStateDecodesLegacyBlobWithoutAppDeletionOwnershipAndRoundTripsFlag() throws {
        let date = Date(timeIntervalSince1970: 1_000)
        let legacy = LegacyManualBlockState(
            applications: ManualLayer(),
            webDomains: ManualLayer(),
            categories: ManualLayer(),
            customDomains: ManualLayer(),
            appDeletionBlocked: ManualEntry(isBlocked: true, date: date),
            migratedAt: nil
        )
        let blob = try PropertyListEncoder().encode(legacy)

        var decoded = try PropertyListDecoder().decode(ManualBlockState.self, from: blob)
        #expect(decoded.appDeletionBlocked == ManualEntry(isBlocked: true, date: date))
        #expect(decoded.appDeletionOwnedByBlockAll == nil)

        decoded.setAppDeletionBlocked(true, ownedByBlockAll: true, at: date.addingTimeInterval(60))
        #expect(decoded.appDeletionOwnedByBlockAll == nil)

        decoded.setAppDeletionBlocked(false, at: date.addingTimeInterval(120))
        decoded.setAppDeletionBlocked(true, ownedByBlockAll: true, at: date.addingTimeInterval(180))
        let roundTripped = try PropertyListDecoder().decode(
            ManualBlockState.self,
            from: PropertyListEncoder().encode(decoded)
        )
        #expect(roundTripped.appDeletionOwnedByBlockAll == true)
    }

    @Test func roundTripPreservesCustomDomains() throws {
        let dto = ScheduleDTO(
            id: UUID(),
            name: "Focus",
            selectionData: Data(),
            startHour: 8,
            startMinute: 30,
            durationMinutes: 120,
            weekdays: [2],
            shouldBlock: true,
            isTimed: true,
            customDomains: ["reddit.com", "news.com"]
        )
        let blob = try PropertyListEncoder().encode(dto)
        let decoded = try PropertyListDecoder().decode(ScheduleDTO.self, from: blob)
        #expect(decoded.customDomains == ["reddit.com", "news.com"])
    }
}
