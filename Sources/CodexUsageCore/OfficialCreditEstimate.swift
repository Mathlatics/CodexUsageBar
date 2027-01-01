import Foundation

/// Always recomputed from the synchronized snapshot, never decremented repeatedly.
public struct OfficialCreditEstimate: Codable, Equatable {
    public let baseline: OfficialCreditSnapshot
    public let spentUSD: Decimal
    public let unpricedModels: [String]
    public let fetchedAt: Date
    public var isComplete: Bool { unpricedModels.isEmpty }
    public var remainingUSD: Decimal { max(0, baseline.remainingUSD - spentUSD) }
    public init(baseline: OfficialCreditSnapshot, spentUSD: Decimal, unpricedModels: [String], fetchedAt: Date) {
        self.baseline = baseline; self.spentUSD = spentUSD
        self.unpricedModels = unpricedModels; self.fetchedAt = fetchedAt
    }
    /// Exclude the minute containing the snapshot to avoid recharging earlier requests.
    /// The sub-minute gap is an explicit approximation, never a prorated day's usage.
    public static func windows(since: Date, end: Date) throws -> [(query: APIQuery, width: String)] {
        let start = Date(timeIntervalSince1970: ceil(since.timeIntervalSince1970 / 60) * 60)
        guard start < end else { return [] }
        let midnight = APIQuery.calendar.startOfDay(for: start).addingTimeInterval(86400)
        var windows = [(try APIQuery(start: start, end: min(midnight, end)), "1m")]
        if midnight < end { windows.append((try APIQuery(start: midnight, end: end), "1d")) }
        return windows
    }
}

extension OpenAIUsageClient {
    public func creditEstimate(baseline: OfficialCreditSnapshot, end: Date, key: String) async throws -> OfficialCreditEstimate {
        guard baseline.checkedAt <= end else { throw APIUsageError.message("额度同步时间晚于当前时间，请重新同步。") }
        var spent: Decimal = 0, unknown = Set<String>()
        for window in try OfficialCreditEstimate.windows(since: baseline.checkedAt, end: end) {
            // Organization-wide credits must never depend on the selected project or period.
            let usage = try await read(path: "usage/completions", query: window.query, key: key, bucketWidth: window.width)
            let estimate = APICostEstimate(usage: usage)
            spent += estimate.totalUSD ?? 0
            unknown.formUnion(estimate.unpricedModels)
        }
        return OfficialCreditEstimate(baseline: baseline, spentUSD: spent, unpricedModels: unknown.sorted(), fetchedAt: end)
    }
}
