import Foundation

public struct QuotaSample: Codable, Equatable {
    public let date: Date
    public let remainingPercent: Int
}

public struct QuotaSeries: Codable, Equatable {
    public let key: String
    public let startedAt: Date
    public let resetsAt: Date
    public var samples: [QuotaSample]

    public static func key(bucketID: String, slot: String, window: RateLimitWindow) -> String? {
        guard let minutes = window.windowDurationMins, minutes > 0,
              let reset = window.resetsAt else { return nil }
        return "\(bucketID)|\(slot)|\(minutes)|\(reset)"
    }
}

/// Stores observed quota snapshots only; never reconstructs usage from token counts.
public struct QuotaHistory: Codable, Equatable {
    public private(set) var series: [String: QuotaSeries] = [:]

    public init() {}

    public mutating func record(bucketID: String, slot: String, window: RateLimitWindow, at date: Date) {
        guard let key = QuotaSeries.key(bucketID: bucketID, slot: slot, window: window),
              let reset = window.resetDate, let minutes = window.windowDurationMins else { return }
        let start = reset.addingTimeInterval(-Double(minutes) * 60)
        // An expired response must not create a fictitious next cycle.
        guard date >= start, date < reset else { return }
        var value = series[key] ?? QuotaSeries(key: key, startedAt: start, resetsAt: reset, samples: [])
        if let last = value.samples.last, date <= last.date { return }
        value.samples.append(QuotaSample(date: date, remainingPercent: window.remainingPercent))
        value.samples = Array(value.samples.suffix(10_000))
        series[key] = value
        let retained = series.values.sorted { $0.resetsAt > $1.resetsAt }.prefix(32)
        series = Dictionary(uniqueKeysWithValues: retained.map { ($0.key, $0) })
    }

    public func current(bucketID: String, slot: String, window: RateLimitWindow) -> QuotaSeries? {
        guard let key = QuotaSeries.key(bucketID: bucketID, slot: slot, window: window) else { return nil }
        return series[key]
    }
}

/// Exponentially weighted least-squares trend with an eight-hour half-life.
/// The projection stays anchored to the latest observed balance.
public struct QuotaForecast {
    public let startsAt: Date
    public let remainingAtStart: Double
    public let percentPerSecond: Double

    public init?(samples: [QuotaSample], now: Date) {
        let observations = samples.filter { $0.date <= now }.sorted { $0.date < $1.date }
        guard observations.count >= 2, let first = observations.first, let last = observations.last,
              last.date.timeIntervalSince(first.date) >= 60 else { return nil }
        // Normalize ages to the latest observation. Relative weights are identical
        // to using now, while avoiding underflow when the data source is stale.
        let times = observations.map { $0.date.timeIntervalSince(last.date) }
        let weights = times.map { exp2($0 / (8 * 60 * 60)) }
        let totalWeight = weights.reduce(0, +)
        let meanTime = zip(times, weights).reduce(0.0) { $0 + $1.0 * $1.1 } / totalWeight
        let meanBalance = zip(observations, weights).reduce(0.0) {
            $0 + Double($1.0.remainingPercent) * $1.1
        } / totalWeight
        var variance = 0.0
        var covariance = 0.0
        for index in observations.indices {
            let timeDelta = times[index] - meanTime
            variance += weights[index] * timeDelta * timeDelta
            covariance += weights[index] * timeDelta * (Double(observations[index].remainingPercent) - meanBalance)
        }
        guard variance > 0 else { return nil }
        startsAt = now
        remainingAtStart = Double(last.remainingPercent)
        percentPerSecond = covariance / variance
    }

    public func remaining(at date: Date) -> Double {
        min(100, max(0, remainingAtStart + percentPerSecond * max(0, date.timeIntervalSince(startsAt))))
    }
}
