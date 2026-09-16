import Foundation
import SQLite3

public struct KeeperCall: Identifiable {
    public let id: Int64
    public let apiName: String
    public let model: String
    public let failed: Bool
    public let latencyMS: Double?
    public let timestamp: Date?
    public let ttftMS: Double?
    public let tokens: Int64?
    public let inputTokens: Int64?
    public let outputTokens: Int64?
    public let cachedTokens: Int64?
    public let reasoningTokens: Int64?
    public let effort: String?
    public let tier: String?
}

public struct KeeperSnapshot {
    public let callCount: Int64
    public let failureCount: Int64
    public let totalTokens: Int64
    public let averageLatencyMS: Double?
    public let averageTTFTMS: Double?
    public let period: KeeperPeriod
    public let selectedModels: [String]?
    public let availableModels: [String]
    public let recentLimit: Int
    public let recent: [KeeperCall]
    public let fetchedAt: Date
    public var successPercent: Double? {
        callCount == 0 ? nil : 100 * Double(callCount - failureCount) / Double(callCount)
    }
}

public enum KeeperReader {
    public static var defaultPath: String {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".local/var/cpa-usage-keeper/app.db").path
    }

    /// A separate read-only connection never changes Keeper's schema or records.
    public static func read(path: String = defaultPath, now: Date = Date(), calendar: Calendar = .current, period: KeeperPeriod = .today, recentLimit: Int = 3, selectedModels: [String]? = nil) throws -> KeeperSnapshot {
        var database: OpaquePointer?
        guard sqlite3_open_v2(path, &database, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK else {
            if let database { sqlite3_close(database) }
            throw failure("无法读取本机 Keeper 数据库")
        }
        guard let database else { throw failure("Keeper 数据库不可用") }
        defer { sqlite3_close(database) }
        sqlite3_busy_timeout(database, 500)
        guard sqlite3_exec(database, "BEGIN", nil, nil, nil) == SQLITE_OK else {
            throw failure("Keeper 数据库忙，请稍后刷新")
        }
        defer { sqlite3_exec(database, "ROLLBACK", nil, nil, nil) }

        let interval = period.interval(now: now, calendar: calendar)
        let start = interval.start
        let end = interval.end
        let limit = min(10, max(0, recentLimit))
        let modelsQuery = try prepare(database, "SELECT DISTINCT model FROM usage_events WHERE model IS NOT NULL AND model != '' ORDER BY model")
        defer { sqlite3_finalize(modelsQuery) }
        var availableModels: [String] = []
        while true {
            let status = sqlite3_step(modelsQuery)
            if status == SQLITE_DONE { break }
            guard status == SQLITE_ROW else { throw failure("模型列表读取失败") }
            if let model = string(modelsQuery, 0) { availableModels.append(model) }
        }
        let modelFilter: String
        if let selectedModels {
            modelFilter = selectedModels.isEmpty ? " AND 0" : " AND model IN (" + Array(repeating: "?", count: selectedModels.count).joined(separator: ",") + ")"
        } else { modelFilter = "" }
        let totals = try prepare(database, """
            SELECT count(*), coalesce(sum(CASE WHEN failed != 0 THEN 1 ELSE 0 END),0),
                   coalesce(sum(total_tokens),0),
                   avg(CASE WHEN failed = 0 AND latency_ms > 0 THEN latency_ms END),
                   avg(CASE WHEN failed = 0 AND ttft_ms > 0 THEN ttft_ms END)
            FROM usage_events
            WHERE julianday(timestamp) >= julianday(?, 'unixepoch')
              AND julianday(timestamp) < julianday(?, 'unixepoch')\(modelFilter)
            """)
        defer { sqlite3_finalize(totals) }
        sqlite3_bind_double(totals, 1, start.timeIntervalSince1970)
        sqlite3_bind_double(totals, 2, end.timeIntervalSince1970)
        bindModels(selectedModels, to: totals)
        guard sqlite3_step(totals) == SQLITE_ROW else { throw failure("Keeper 统计读取失败") }
        let count = sqlite3_column_int64(totals, 0)
        let failures = sqlite3_column_int64(totals, 1)
        let tokens = sqlite3_column_int64(totals, 2)
        let latencyAverage = sqlite3_column_type(totals, 3) == SQLITE_NULL ? nil : sqlite3_column_double(totals, 3)
        let ttftAverage = sqlite3_column_type(totals, 4) == SQLITE_NULL ? nil : sqlite3_column_double(totals, 4)

        let rows = try prepare(database, """
            SELECT id, model, failed, latency_ms, (julianday(timestamp)-2440587.5)*86400, ttft_ms, total_tokens,
                   input_tokens, output_tokens, cached_tokens, reasoning_tokens, reasoning_effort,
                   coalesce(nullif(response_service_tier,''), nullif(service_tier,'')),
                   coalesce((SELECT coalesce(nullif(trim(k.key_alias),''),'未命名 API')
                     FROM cpa_api_keys k WHERE k.api_key=usage_events.api_group_key LIMIT 1),'未知 API')
            FROM usage_events
            WHERE julianday(timestamp) >= julianday(?, 'unixepoch')
              AND julianday(timestamp) < julianday(?, 'unixepoch')\(modelFilter)
            ORDER BY julianday(timestamp) DESC, id DESC LIMIT ?
            """)
        defer { sqlite3_finalize(rows) }
        sqlite3_bind_double(rows, 1, start.timeIntervalSince1970)
        sqlite3_bind_double(rows, 2, end.timeIntervalSince1970)
        bindModels(selectedModels, to: rows)
        sqlite3_bind_int(rows, Int32(3 + (selectedModels?.count ?? 0)), Int32(limit))
        var recent: [KeeperCall] = []
        while true {
            let result = sqlite3_step(rows)
            if result == SQLITE_DONE { break }
            guard result == SQLITE_ROW else { throw failure("Keeper 最近调用读取失败") }
            let model = sqlite3_column_text(rows, 1).map { String(cString: $0) } ?? "未知模型"
            let latency = sqlite3_column_type(rows, 3) == SQLITE_NULL ? nil : sqlite3_column_double(rows, 3)
            let date = sqlite3_column_type(rows, 4) == SQLITE_NULL ? nil : Date(timeIntervalSince1970: sqlite3_column_double(rows, 4))
            recent.append(KeeperCall(id: sqlite3_column_int64(rows, 0), apiName: string(rows, 13) ?? "未知 API", model: model, failed: sqlite3_column_int(rows, 2) != 0, latencyMS: latency, timestamp: date, ttftMS: sqlite3_column_type(rows, 5) == SQLITE_NULL ? nil : sqlite3_column_double(rows, 5), tokens: sqlite3_column_type(rows, 6) == SQLITE_NULL ? nil : sqlite3_column_int64(rows, 6),
                inputTokens: integer(rows, 7), outputTokens: integer(rows, 8),
                cachedTokens: integer(rows, 9), reasoningTokens: integer(rows, 10),
                effort: string(rows, 11), tier: string(rows, 12)))
        }
        return KeeperSnapshot(callCount: count, failureCount: failures, totalTokens: tokens, averageLatencyMS: latencyAverage, averageTTFTMS: ttftAverage, period: period, selectedModels: selectedModels, availableModels: availableModels, recentLimit: limit, recent: recent, fetchedAt: now)
    }

    private static func bindModels(_ models: [String]?, to statement: OpaquePointer) {
        for (index, model) in (models ?? []).enumerated() {
            _ = model.withCString { sqlite3_bind_text(statement, Int32(index + 3), $0, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) }
        }
    }

    private static func integer(_ statement: OpaquePointer, _ column: Int32) -> Int64? {
        sqlite3_column_type(statement, column) == SQLITE_NULL ? nil : sqlite3_column_int64(statement, column)
    }
    private static func string(_ statement: OpaquePointer, _ column: Int32) -> String? {
        guard let text = sqlite3_column_text(statement, column) else { return nil }
        let value = String(cString: text)
        return value.isEmpty ? nil : value
    }

    private static func prepare(_ database: OpaquePointer, _ sql: String) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw failure("Keeper 数据格式不兼容")
        }
        return statement
    }

    private static func failure(_ text: String) -> NSError {
        NSError(domain: "KeeperReader", code: 1, userInfo: [NSLocalizedDescriptionKey: text])
    }
}
