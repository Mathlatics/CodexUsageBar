import Foundation

public struct RateLimitWindow: Codable, Equatable {
    public let usedPercent: Int
    public let windowDurationMins: Int64?
    public let resetsAt: Int64?

    public init(usedPercent: Int, windowDurationMins: Int64?, resetsAt: Int64?) {
        self.usedPercent = usedPercent
        self.windowDurationMins = windowDurationMins
        self.resetsAt = resetsAt
    }

    public var clampedUsedPercent: Int {
        min(100, max(0, usedPercent))
    }

    public var remainingPercent: Int {
        100 - clampedUsedPercent
    }

    public var resetDate: Date? {
        resetsAt.map { Date(timeIntervalSince1970: TimeInterval($0)) }
    }
}

public struct CreditsSnapshot: Codable, Equatable {
    public let hasCredits: Bool
    public let unlimited: Bool
    public let balance: String?
}

public struct SpendControlLimitSnapshot: Codable, Equatable {
    public let limit: String
    public let remainingPercent: Int
    public let resetsAt: Int64
    public let used: String
}

public struct RateLimitBucket: Codable, Equatable {
    public let limitId: String?
    public let limitName: String?
    public let primary: RateLimitWindow?
    public let secondary: RateLimitWindow?
    public let credits: CreditsSnapshot?
    public let individualLimit: SpendControlLimitSnapshot?
    public let planType: String?
    public let rateLimitReachedType: String?
}

public struct RateLimitResetCredit: Codable, Equatable {
    public let id: String?
    public let resetType: String?
    public let status: String?
    public let grantedAt: Int64?
    public let expiresAt: Int64?
    public let title: String?
    public let description: String?
}

public struct RateLimitResetCredits: Codable, Equatable {
    public let availableCount: Int64
    public let credits: [RateLimitResetCredit]?
}

public struct MeteredRateLimit: Identifiable, Equatable {
    public let id: String
    public let bucket: RateLimitBucket

    public init(id: String, bucket: RateLimitBucket) {
        self.id = id
        self.bucket = bucket
    }
}

public struct RateLimitsResponse: Codable, Equatable {
    public let rateLimits: RateLimitBucket
    public let rateLimitsByLimitId: [String: RateLimitBucket]?
    public let rateLimitResetCredits: RateLimitResetCredits?

    public var orderedBuckets: [MeteredRateLimit] {
        let values: [MeteredRateLimit]
        if let buckets = rateLimitsByLimitId, !buckets.isEmpty {
            values = buckets.map { key, value in
                MeteredRateLimit(id: value.limitId ?? key, bucket: value)
            }
        } else {
            values = [MeteredRateLimit(id: rateLimits.limitId ?? "codex", bucket: rateLimits)]
        }

        return values.sorted { lhs, rhs in
            if lhs.id == "codex" { return true }
            if rhs.id == "codex" { return false }
            let lhsName = lhs.bucket.limitName ?? lhs.id
            let rhsName = rhs.bucket.limitName ?? rhs.id
            return lhsName.localizedStandardCompare(rhsName) == .orderedAscending
        }
    }

    public var primaryCodexBucket: MeteredRateLimit? {
        orderedBuckets.first(where: { $0.id == "codex" }) ?? orderedBuckets.first
    }
}

public struct TokenUsageSummary: Codable, Equatable {
    public let lifetimeTokens: Int64?
    public let peakDailyTokens: Int64?
    public let longestRunningTurnSec: Int64?
    public let currentStreakDays: Int64?
    public let longestStreakDays: Int64?
}

public struct DailyUsageBucket: Codable, Equatable, Identifiable {
    public let startDate: String
    public let tokens: Int64

    public var id: String { startDate }
}

public struct TokenUsageResponse: Codable, Equatable {
    public let summary: TokenUsageSummary
    public let dailyUsageBuckets: [DailyUsageBucket]?
}

public struct UsageSnapshot: Equatable {
    public let rateLimits: RateLimitsResponse
    public let tokenUsage: TokenUsageResponse?
    public let fetchedAt: Date
    public let tokenUsageFetchedAt: Date?
    public let serverUserAgent: String?

    public init(
        rateLimits: RateLimitsResponse,
        tokenUsage: TokenUsageResponse?,
        fetchedAt: Date = Date(),
        tokenUsageFetchedAt: Date? = nil,
        serverUserAgent: String?
    ) {
        self.rateLimits = rateLimits
        self.tokenUsage = tokenUsage
        self.fetchedAt = fetchedAt
        self.tokenUsageFetchedAt = tokenUsageFetchedAt
        self.serverUserAgent = serverUserAgent
    }
}
