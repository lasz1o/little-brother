import Foundation
import LBDomain

/// Abgleich registrierter Bedingungen mit einem neuen Plan. Erst `removals` ausführen, dann
/// `additions`; danach sind höchstens `MonitoringPlan.maxConditions` Bedingungen registriert.
public struct MonitoringDiff: Hashable, Sendable {
    public var removals: [String]
    public var additions: [MonitoringPlan.Region]

    /// `plan == nil` entfernt alles. Fremde oder veraltete Kennungen werden immer entfernt.
    public init(current: some Collection<String>, plan: MonitoringPlan?) {
        let desired = Self.limited(plan?.allRegions ?? [])
        let desiredIDs = Set(desired.map(\.id))
        let currentIDs = Set(current)
        removals = currentIDs.subtracting(desiredIDs).sorted()
        additions = desired.filter { !currentIDs.contains($0.id) }
    }

    public var isEmpty: Bool { removals.isEmpty && additions.isEmpty }

    /// Schützt die 20er-Grenze auch bei fehlerhaften Plänen; die Refresh-Region (zuletzt) bleibt erhalten.
    private static func limited(_ regions: [MonitoringPlan.Region]) -> [MonitoringPlan.Region] {
        var seen = Set<String>()
        let unique = regions.filter { seen.insert($0.id).inserted }
        guard unique.count > MonitoringPlan.maxConditions else { return unique }
        guard let last = unique.last else { return [] }
        return Array(unique.prefix(MonitoringPlan.maxConditions - 1)) + [last]
    }
}
