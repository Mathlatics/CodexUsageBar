import CodexUsageCore
import Foundation
import SQLite3

enum SelfTestError: Error, CustomStringConvertible {
    case failed(String)

    var description: String {
        switch self {
        case .failed(let message): return message
        }
    }
}

func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    guard condition() else { throw SelfTestError.failed(message) }
}

do {
    try runBrowserCreditBridgeTests()
    try runOfficialCreditsTests()
    try MainActor.assumeIsolated { try runCreditWebFixtureTests() }
    try runOpenAIUsageTests()
    let historyStart = Date(timeIntervalSince1970: 1_000_000)
    let historyWindow = RateLimitWindow(usedPercent: 20, windowDurationMins: 300, resetsAt: 1_018_000)
    var history = QuotaHistory()
    history.record(bucketID: "codex", slot: "primary", window: historyWindow, at: historyStart.addingTimeInterval(600))
    history.record(bucketID: "codex", slot: "primary", window: historyWindow, at: historyStart.addingTimeInterval(600))
    let firstSeries = history.current(bucketID: "codex", slot: "primary", window: historyWindow)
    try expect(firstSeries?.samples.count == 1, "duplicate snapshot must not add a point")
    try expect(firstSeries?.startedAt == historyStart, "history starts at reset minus duration")
    try expect(firstSeries?.samples.first?.date == historyStart.addingTimeInterval(600), "missing history must not be fabricated")
    try expect(firstSeries?.samples.first?.remainingPercent == 80, "history records remaining quota")
    let nextWindow = RateLimitWindow(usedPercent: 0, windowDurationMins: 300, resetsAt: 1_036_000)
    history.record(bucketID: "codex", slot: "primary", window: nextWindow, at: historyStart.addingTimeInterval(18_100))
    try expect(history.current(bucketID: "codex", slot: "primary", window: nextWindow)?.samples.count == 1, "new reset starts a separate curve")
    history.record(bucketID: "codex", slot: "primary", window: historyWindow, at: historyStart.addingTimeInterval(18_100))
    try expect(history.current(bucketID: "codex", slot: "primary", window: historyWindow)?.samples.count == 1, "expired snapshots must not extend the old cycle")
    let restoredHistory = try JSONDecoder().decode(QuotaHistory.self, from: JSONEncoder().encode(history))
    try expect(restoredHistory == history, "quota history survives persistence")

    var forecastHistory = QuotaHistory()
    for (seconds, used) in [(0.0, 0), (600.0, 10), (1200.0, 20)] {
        forecastHistory.record(bucketID: "codex", slot: "primary", window: RateLimitWindow(usedPercent: used, windowDurationMins: 300, resetsAt: 1_018_000), at: historyStart.addingTimeInterval(seconds))
    }
    let forecastSamples = forecastHistory.current(bucketID: "codex", slot: "primary", window: historyWindow)!.samples
    let forecastNow = historyStart.addingTimeInterval(1200)
    let forecast = QuotaForecast(samples: forecastSamples, now: forecastNow)!
    try expect(abs(forecast.remaining(at: forecastNow.addingTimeInterval(600)) - 70) < 0.001, "linear regression predicts known consumption rate")
    try expect(forecast.remaining(at: forecastNow) == 80, "forecast joins current balance")
    try expect(forecast.remaining(at: forecastNow.addingTimeInterval(10_000)) == 0, "forecast never goes below zero")
    try expect(QuotaForecast(samples: Array(forecastSamples.prefix(1)), now: forecastNow) == nil, "a single observation cannot define a trend")

    var weightedHistory = QuotaHistory()
    let weeklyReset = Int64(historyStart.timeIntervalSince1970) + 7 * 24 * 3600
    let weeklyWindow = RateLimitWindow(usedPercent: 20, windowDurationMins: 10080, resetsAt: weeklyReset)
    for (hours, used) in [(0.0, 0), (8.0, 0), (16.0, 20)] {
        weightedHistory.record(bucketID: "codex", slot: "primary",
                               window: RateLimitWindow(usedPercent: used, windowDurationMins: 10080, resetsAt: weeklyReset),
                               at: historyStart.addingTimeInterval(hours * 3600))
    }
    let weightedSamples = weightedHistory.current(bucketID: "codex", slot: "primary", window: weeklyWindow)!.samples
    let weightedNow = historyStart.addingTimeInterval(16 * 3600)
    let weighted = QuotaForecast(samples: weightedSamples, now: weightedNow)!
    // Eight-hour spacing yields weights 0.25, 0.5, 1 and slope -20/13 percent/hour.
    try expect(abs(weighted.percentPerSecond * 3600 + 20.0 / 13.0) < 0.000001, "forecast uses eight-hour exponential half-life")
    try expect(weighted.percentPerSecond * 3600 < -1.25, "recent acceleration outweighs older flat usage")
    try expect(weighted.remaining(at: weightedNow) == 80, "weighted forecast stays anchored to actual balance")
    let delayed = QuotaForecast(samples: weightedSamples, now: weightedNow.addingTimeInterval(3600))!
    try expect(abs(delayed.percentPerSecond - weighted.percentPerSecond) < 0.000001, "relative weights remain stable without new samples")

    let rateLimitJSON = #"""
    {
      "rateLimits": {
        "limitId": "codex",
        "primary": { "usedPercent": 30, "windowDurationMins": 300, "resetsAt": 1783670830 },
        "secondary": { "usedPercent": 16, "windowDurationMins": 10080, "resetsAt": 1784238888 },
        "planType": "plus"
      },
      "rateLimitsByLimitId": {
        "codex_other": {
          "limitName": "Other Codex Bucket",
          "primary": { "usedPercent": 8, "windowDurationMins": 60, "resetsAt": null },
          "unknownFutureField": true
        },
        "codex": {
          "limitId": "codex",
          "primary": { "usedPercent": 30, "windowDurationMins": 300, "resetsAt": 1783670830 },
          "secondary": null,
          "planType": "plus"
        }
      },
      "rateLimitResetCredits": { "availableCount": 2 }
    }
    """#

    let limits = try JSONDecoder().decode(RateLimitsResponse.self, from: Data(rateLimitJSON.utf8))
    try expect(limits.orderedBuckets.map(\.id) == ["codex", "codex_other"], "dynamic bucket ordering")
    try expect(limits.primaryCodexBucket?.bucket.primary?.remainingPercent == 70, "remaining percentage")
    try expect(limits.rateLimitResetCredits?.availableCount == 2, "reset credit count")
    try expect(RateLimitWindow(usedPercent: -5, windowDurationMins: nil, resetsAt: nil).remainingPercent == 100, "lower clamp")
    try expect(RateLimitWindow(usedPercent: 135, windowDurationMins: nil, resetsAt: nil).remainingPercent == 0, "upper clamp")

    let tokenJSON = #"""
    {
      "summary": {
        "lifetimeTokens": 1234567,
        "peakDailyTokens": null,
        "longestRunningTurnSec": 540,
        "currentStreakDays": 8,
        "longestStreakDays": 14
      },
      "dailyUsageBuckets": [
        { "startDate": "2026-07-09", "tokens": 12345 }
      ]
    }
    """#

    let usage = try JSONDecoder().decode(TokenUsageResponse.self, from: Data(tokenJSON.utf8))
    try expect(usage.summary.lifetimeTokens == 1_234_567, "lifetime tokens")
    try expect(usage.summary.peakDailyTokens == nil, "nullable token metric")
    try expect(usage.dailyUsageBuckets?.first?.tokens == 12_345, "daily token bucket")

    // Different timestamp offsets must count toward the same local calendar day.
    let fixture = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".db")
    defer { try? FileManager.default.removeItem(at: fixture) }
    var db: OpaquePointer?
    try expect(sqlite3_open(fixture.path, &db) == SQLITE_OK, "create Keeper fixture")
    let fixtureSQL = """
        CREATE TABLE usage_events(id INTEGER, model TEXT, failed INTEGER, latency_ms INTEGER, timestamp TEXT, total_tokens INTEGER, ttft_ms INTEGER);
        INSERT INTO usage_events VALUES(1,'previous',0,100,'2026-09-12T15:59:59Z',1000,20);
        INSERT INTO usage_events VALUES(2,'success',0,1200,'2026-09-13T00:00:00+08:00',100,200);
        INSERT INTO usage_events VALUES(3,'failure',1,NULL,'2026-09-12T17:00:00Z',20,9999);
        INSERT INTO usage_events VALUES(4,'tomorrow',0,0,'2026-09-14T00:00:00+08:00',2000,0);
        INSERT INTO usage_events VALUES(5,'older',0,400,'2026-09-10T00:00:00+08:00',500,0);
        CREATE TABLE cpa_api_keys(api_key TEXT, key_alias TEXT);
        INSERT INTO cpa_api_keys VALUES('fixture-only', 'Test API');
        ALTER TABLE usage_events ADD COLUMN api_group_key TEXT;
        UPDATE usage_events SET api_group_key='fixture-only' WHERE id=2;
        ALTER TABLE usage_events ADD COLUMN input_tokens INTEGER;
        ALTER TABLE usage_events ADD COLUMN output_tokens INTEGER;
        ALTER TABLE usage_events ADD COLUMN cached_tokens INTEGER;
        ALTER TABLE usage_events ADD COLUMN reasoning_tokens INTEGER;
        ALTER TABLE usage_events ADD COLUMN reasoning_effort TEXT;
        ALTER TABLE usage_events ADD COLUMN service_tier TEXT;
        ALTER TABLE usage_events ADD COLUMN response_service_tier TEXT;
        UPDATE usage_events SET input_tokens=100,output_tokens=20,cached_tokens=80,reasoning_tokens=5,
            reasoning_effort='xhigh',service_tier='auto',response_service_tier='priority' WHERE id=2;
        """
    try expect(sqlite3_exec(db, fixtureSQL, nil, nil, nil) == SQLITE_OK, "populate Keeper fixture")
    sqlite3_close(db)
    let fixtureBytes = try Data(contentsOf: fixture)
    var localCalendar = Calendar(identifier: .gregorian)
    localCalendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
    let today = ISO8601DateFormatter().date(from: "2026-09-13T12:00:00+08:00")!
    let keeper = try KeeperReader.read(path: fixture.path, now: today, calendar: localCalendar)
    try expect(keeper.callCount == 2 && keeper.failureCount == 1 && keeper.totalTokens == 120, "Keeper local-day totals and exclusive end")
    try expect(keeper.successPercent == 50, "Keeper success percentage")
    try expect(keeper.recent.map(\.id) == [3,2], "Keeper recent calls ordered by absolute time")
    try expect(keeper.recent[0].latencyMS == nil && keeper.recent[0].failed, "Keeper missing latency and failed state")
    try expect(keeper.recent[1].apiName == "Test API" && keeper.recent[0].apiName == "未知 API", "API alias lookup never substitutes a raw key")
    let filtered = try KeeperReader.read(path: fixture.path, now: today, calendar: localCalendar, selectedModels: ["success"])
    try expect(filtered.callCount == 1 && filtered.totalTokens == 100 && filtered.recent.map(\.model) == ["success"], "model filter applies to totals and recent calls")
    let none = try KeeperReader.read(path: fixture.path, now: today, calendar: localCalendar, selectedModels: [])
    try expect(none.callCount == 0 && none.recent.isEmpty && !none.availableModels.isEmpty, "empty model selection retains available model choices")
    let quoted = try KeeperReader.read(path: fixture.path, now: today, calendar: localCalendar, selectedModels: ["success' OR 1=1 --"])
    try expect(quoted.callCount == 0, "model selection is parameter bound")
    let detailed = keeper.recent[1]
    try expect(detailed.inputTokens == 100 && detailed.outputTokens == 20 && detailed.cachedTokens == 80 && detailed.reasoningTokens == 5, "call token details map correctly")
    try expect(detailed.effort == "xhigh" && detailed.tier == "priority", "response service tier takes precedence")
    try expect(keeper.recent[0].inputTokens == nil && keeper.recent[0].effort == nil, "missing call details remain unavailable")
    let bytesAfterRead = try Data(contentsOf: fixture)
    try expect(bytesAfterRead == fixtureBytes, "Keeper leaves database unchanged")
    let empty = try KeeperReader.read(path: fixture.path, now: today.addingTimeInterval(86400 * 5), calendar: localCalendar)
    try expect(empty.callCount == 0 && empty.totalTokens == 0 && empty.successPercent == nil, "Keeper empty day is not a false success rate")

    try expect(keeper.averageLatencyMS == 1200 && keeper.averageTTFTMS == 200, "timing averages exclude failed calls")
    let rollingDay = try KeeperReader.read(path: fixture.path, now: today, calendar: localCalendar, period: .day, recentLimit: 1)
    try expect(rollingDay.callCount == 3 && rollingDay.recent.map(\.id) == [3], "rolling day and recent limit")
    let rollingWeek = try KeeperReader.read(path: fixture.path, now: today, calendar: localCalendar, period: .week, recentLimit: 0)
    try expect(rollingWeek.callCount == 4 && rollingWeek.recent.isEmpty, "rolling week with hidden recent calls")
    let suite = "KeeperPreferencesTest." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    var customized = KeeperPreferences()
    customized.metricOrder.reverse()
    customized.fieldOrder.reverse()
    customized.metrics = [.latency, .tokens]
    customized.fields = [.model, .ttft]
    customized.compactMetrics = true
    customized.recentFirst = true
    customized.twoLineCalls = true
    customized.period = .week
    customized.recentCount = 10
    customized.save(to: defaults)
    try expect(KeeperPreferences.load(from: defaults) == customized, "custom layout, order, fields and period survive reload")
    var legacy = customized
    legacy.fieldOrder = [.time, .model, .latency, .ttft, .tokens]
    legacy.save(to: defaults)
    let migrated = KeeperPreferences.load(from: defaults)
    try expect(Array(migrated.fieldOrder.prefix(5)) == legacy.fieldOrder && migrated.fields == legacy.fields + [.apiName], "new field migration preserves existing order and selections")
    try expect(migrated.fieldOrder.contains(.inputTokens) && migrated.fieldOrder.contains(.tier), "new fields available after migration")
    defaults.set(Data("invalid".utf8), forKey: KeeperPreferences.storageKey)
    try expect(KeeperPreferences.load(from: defaults) == KeeperPreferences(), "invalid preferences recover to defaults")

    print("CodexUsageCoreSelfTest: all checks passed")

    if CommandLine.arguments.contains("--live") {
        guard let executableURL = CodexExecutableLocator.locate() else {
            throw SelfTestError.failed("live test could not locate codex")
        }

        let client = CodexAppServerClient(executableURL: executableURL)
        var liveSnapshot: UsageSnapshot?
        var liveError: Error?
        var completed = false

        client.onSnapshot = { snapshot in
            liveSnapshot = snapshot
            if snapshot.tokenUsage != nil, snapshot.tokenUsageFetchedAt != nil {
                completed = true
            }
        }
        client.onError = { error in
            liveError = error
            completed = true
        }
        client.start()

        let deadline = Date().addingTimeInterval(90)
        while !completed, Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        client.stop()

        guard let liveSnapshot else {
            throw SelfTestError.failed("live App Server test timed out: \(liveError?.localizedDescription ?? "no response")")
        }
        try expect(!liveSnapshot.rateLimits.orderedBuckets.isEmpty, "live rate-limit buckets")
        try expect(liveSnapshot.rateLimits.primaryCodexBucket?.bucket.primary != nil, "live primary Codex window")
        try expect(liveSnapshot.tokenUsage != nil, "live token usage")
        try expect(liveSnapshot.tokenUsageFetchedAt != nil, "live token usage timestamp")

        let remaining = liveSnapshot.rateLimits.primaryCodexBucket?.bucket.primary?.remainingPercent ?? -1
        print("CodexUsageCoreSelfTest: live App Server check passed (\(liveSnapshot.rateLimits.orderedBuckets.count) buckets, primary remaining \(remaining)%)")
    }
} catch {
    fputs("CodexUsageCoreSelfTest failed: \(error)\n", stderr)
    exit(1)
}
