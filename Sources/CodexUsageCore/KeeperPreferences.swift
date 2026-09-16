import Foundation

public enum KeeperPeriod: String, Codable, CaseIterable, Identifiable {
    case today, day, week
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .today: return "今日"
        case .day: return "近 24 小时"
        case .week: return "近 7 天"
        }
    }
    public func interval(now: Date, calendar: Calendar) -> DateInterval {
        if self == .today {
            let start = calendar.startOfDay(for: now)
            return DateInterval(start: start, end: calendar.date(byAdding: .day, value: 1, to: start)!)
        }
        return DateInterval(start: now.addingTimeInterval(self == .day ? -86400 : -7 * 86400), end: now)
    }
}

public enum KeeperMetric: String, Codable, CaseIterable, Identifiable {
    case calls, success, tokens, latency, ttft
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .calls: return "调用数"
        case .success: return "成功率"
        case .tokens: return "Token 总量"
        case .latency: return "平均耗时"
        case .ttft: return "平均首字延迟"
        }
    }
}

public enum KeeperField: String, Codable, CaseIterable, Identifiable {
    case model, latency, ttft, tokens, time, inputTokens, outputTokens, cachedTokens, reasoningTokens, effort, tier, apiName
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .model: return "模型"
        case .latency: return "耗时"
        case .ttft: return "首字延迟"
        case .tokens: return "Token"
        case .time: return "时间"
        case .inputTokens: return "输入 Token"
        case .outputTokens: return "输出 Token"
        case .cachedTokens: return "缓存 Token"
        case .reasoningTokens: return "推理 Token"
        case .effort: return "推理强度"
        case .tier: return "服务等级"
        case .apiName: return "API 名称"
        }
    }
}

public struct KeeperPreferences: Codable, Equatable {
    public var period: KeeperPeriod = .today
    public var recentCount: Int = 3
    public var metrics: [KeeperMetric] = [.calls, .success, .tokens]
    public var fields: [KeeperField] = [.model, .apiName, .latency, .time]
    public var metricOrder: [KeeperMetric] = KeeperMetric.allCases
    public var fieldOrder: [KeeperField] = KeeperField.allCases
    // Retain legacy fields solely to migrate existing saved layout choices.
    public var compactMetrics = false
    // Optional so existing saved preferences retain all prior choices.
    public var compactColumns: Int? = nil
    public var cardColumns: Int? = nil
    public var resolvedCardColumns: Int {
        if let cardColumns, (1...3).contains(cardColumns) { return cardColumns }
        return compactMetrics ? (compactColumns == 3 ? 3 : 2) : 3
    }
    public var selectedModels: [String]? = nil
    public var recentFirst = false
    public var twoLineCalls = false
    public init() {}
    public static let storageKey = "keeperDisplayPreferences.v1"
    public static func load(from defaults: UserDefaults = .standard) -> Self {
        guard let data = defaults.data(forKey: storageKey),
              var value = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        if ![0, 3, 5, 10].contains(value.recentCount) { value.recentCount = 3 }
        if !value.fieldOrder.contains(.apiName) {
            value.fields.append(.apiName)
        }
        // Append newly available fields without changing the user's selection or order.
        for field in KeeperField.allCases where !value.fieldOrder.contains(field) {
            value.fieldOrder.append(field)
        }
        return value
    }
    public func save(to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.storageKey) }
    }
}
