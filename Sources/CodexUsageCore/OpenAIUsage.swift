import Foundation

public enum APIPeriod: String, Codable, CaseIterable, Identifiable {
    case today, week, month
    public var id: String { rawValue }
    public var title: String { self == .today ? "今日" : self == .week ? "近 7 天" : "本月" }
    public func start(now: Date) -> Date {
        let calendar = APIQuery.calendar
        let today = calendar.startOfDay(for: now)
        switch self {
        case .today: return today
        case .week: return calendar.date(byAdding: .day, value: -6, to: today)!
        case .month: return calendar.dateInterval(of: .month, for: now)!.start
        }
    }
}

public struct APIBudget: Codable, Equatable {
    public var totalUSD: Decimal
    public var start: Date
    public init(totalUSD: Decimal, start: Date) { self.totalUSD = totalUSD; self.start = APIQuery.calendar.startOfDay(for: start) }
    public func remaining(spent: Decimal) -> Decimal { totalUSD - spent }
    public func fraction(spent: Decimal) -> Double {
        guard totalUSD > 0 else { return 0 }
        return min(1, max(0, NSDecimalNumber(decimal: spent / totalUSD).doubleValue))
    }
}

public struct APIPreferences: Codable, Equatable {
    public var period: APIPeriod = .week
    public var projectID = ""
    public var projectName = ""
    public var budget: APIBudget?
    public init() {}
    public static let storageKey = "openAIUsagePreferences.v1"
    public static func load(from defaults: UserDefaults = .standard) -> Self {
        guard let data = defaults.data(forKey: storageKey), let value = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return value
    }
    public func save(to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.storageKey) }
    }
}

public struct APIQuery: Equatable {
    public let start: Date
    public let end: Date
    public let projectID: String
    public static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(secondsFromGMT: 0)!; return calendar
    }
    public init(start: Date, end: Date, projectID: String = "") throws {
        let id = projectID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard id.isEmpty || (id.hasPrefix("proj_") && id.count > 5 && id.count <= 200 && id.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95 })) else {
            throw APIUsageError.message("项目 ID 应为完整的 proj_…，不能填写项目名称或 API Key；留空查询整个组织。")
        }
        guard end > start, end.timeIntervalSince(start) <= 3660 * 86400 else { throw APIUsageError.message("起算日期应早于当前时间，查询范围不能超过 10 年。") }
        self.start = start; self.end = end; self.projectID = id
    }
}

public struct APITokens: Equatable {
    public var input: Int64 = 0
    public var output: Int64 = 0
    public var cached: Int64 = 0
    public var calls: Int64 = 0
    public var textInput: Int64? = 0
    public var imageInput: Int64? = 0
    public var cachedTextInput: Int64? = 0
    public var cachedImageInput: Int64? = 0
    public var textOutput: Int64? = 0
    public var imageOutput: Int64? = 0
    public var total: Int64 { input + output }
    public init() {}
    public mutating func add(_ other: Self) {
        input += other.input; output += other.output; cached += other.cached; calls += other.calls
        func sum(_ a: Int64?, _ b: Int64?) -> Int64? { guard let a, let b else { return nil }; return a + b }
        textInput = sum(textInput, other.textInput); imageInput = sum(imageInput, other.imageInput)
        cachedTextInput = sum(cachedTextInput, other.cachedTextInput); cachedImageInput = sum(cachedImageInput, other.cachedImageInput)
        textOutput = sum(textOutput, other.textOutput); imageOutput = sum(imageOutput, other.imageOutput)
    }
}
public struct APIModelUsage: Identifiable, Equatable {
    public let id: String
    public var tokens: APITokens
    public init(id: String, tokens: APITokens) { self.id = id; self.tokens = tokens }
}
public struct APIDay: Identifiable, Equatable {
    public var id: Date { date }
    public let date: Date
    public var tokens: APITokens
    public var costs: [String: Decimal]
}
public struct APICostItem: Identifiable, Equatable {
    public var id: String { currency + ":" + name }
    public let name: String
    public let currency: String
    public var value: Decimal
}
public struct APIUsageData: Equatable {
    public var days: [APIDay] = []
    public var models: [APIModelUsage] = []
    public var modelDays: [String: [APIDay]] = [:]
    public var costs: [String: Decimal] = [:]
    public var costItems: [APICostItem] = []
    public var total: APITokens { models.reduce(into: APITokens()) { $0.add($1.tokens) } }
}
public struct APIReport {
    public let query: APIQuery
    public let usage: APIUsageData?
    public let costs: APIUsageData?
    public let budget: APIBudget?
    public let budgetCosts: APIUsageData?
    public let usageError: String?
    public let costsError: String?
    public let budgetError: String?
    public let fetchedAt: Date
    public init(query: APIQuery, usage: APIUsageData?, costs: APIUsageData?, budget: APIBudget?, budgetCosts: APIUsageData?, usageError: String?, costsError: String?, budgetError: String?, fetchedAt: Date) {
        self.query = query; self.usage = usage; self.costs = costs; self.budget = budget; self.budgetCosts = budgetCosts
        self.usageError = usageError; self.costsError = costsError; self.budgetError = budgetError; self.fetchedAt = fetchedAt
    }
}
public struct APIProject: Identifiable, Decodable {
    public let id: String
    public let name: String
}
public enum APIUsageError: LocalizedError {
    case message(String)
    public var errorDescription: String? { if case .message(let text) = self { return text }; return nil }
}

private struct APIPage: Decodable {
    let data: [APIBucket]
    let has_more: Bool
    let next_page: String?
}
private struct APIBucket: Decodable {
    let start_time: Double
    let results: [APIRecord]
}
private struct APIRecord: Decodable {
    struct Amount: Decodable {
        let currency: String?
        let value: Decimal?
        private enum CodingKeys: String, CodingKey { case currency, value }
        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            currency = try fields.decodeIfPresent(String.self, forKey: .currency)
            if try !fields.contains(.value) || fields.decodeNil(forKey: .value) { value = nil }
            else if let number = try? fields.decode(Decimal.self, forKey: .value) { value = number }
            else {
                let text = try fields.decode(String.self, forKey: .value)
                guard text.range(of: #"^-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?$"#, options: .regularExpression) != nil,
                      let amount = OpenAIUsageClient.exactZero(text) ? Decimal(0) : Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")), !amount.isNaN else {
                    throw DecodingError.dataCorruptedError(forKey: .value, in: fields, debugDescription: "Invalid monetary amount")
                }
                value = amount
            }
        }
    }
    let model: String?
    let input_tokens: Int64?
    let output_tokens: Int64?
    let input_cached_tokens: Int64?
    let num_model_requests: Int64?
    let input_text_tokens: Int64?
    let input_image_tokens: Int64?
    let input_cached_text_tokens: Int64?
    let input_cached_image_tokens: Int64?
    let output_text_tokens: Int64?
    let output_image_tokens: Int64?
    let amount: Amount?
    let line_item: String?
}

public struct OpenAIUsageClient {
    public let session: URLSession
    public init(session: URLSession = URLSession(configuration: .ephemeral)) { self.session = session }

    public static func url(path: String, query: APIQuery, group: String, page: String? = nil, bucketWidth: String = "1d") -> URL {
        var url = URLComponents(string: "https://api.openai.com/v1/organization/" + path)!
        var items = [URLQueryItem(name: "start_time", value: String(Int(query.start.timeIntervalSince1970))), URLQueryItem(name: "end_time", value: String(Int(query.end.timeIntervalSince1970))), URLQueryItem(name: "bucket_width", value: bucketWidth), URLQueryItem(name: "limit", value: bucketWidth == "1m" ? "1440" : "31"), URLQueryItem(name: "group_by", value: group)]
        if !query.projectID.isEmpty { items.append(URLQueryItem(name: "project_ids", value: query.projectID)) }
        if let page { items.append(URLQueryItem(name: "page", value: page)) }
        url.queryItems = items
        return url.url!
    }
    public func read(path: String, query: APIQuery, key: String, bucketWidth: String = "1d") async throws -> APIUsageData {
        var cursor: String?, cursors = Set<String>(), buckets: [APIBucket] = []
        let deadline = Date().addingTimeInterval(150)
        for _ in 0..<150 {
            try Task.checkCancellation()
            guard Date() < deadline else { throw APIUsageError.message("分页查询超时，请缩短起算范围后重试。") }
            let group = path == "costs" ? "line_item" : "model"
            let data = try await request(url: Self.url(path: path, query: query, group: group, page: cursor, bucketWidth: bucketWidth), key: key)
            let page: APIPage
            do { page = try JSONDecoder().decode(APIPage.self, from: Self.normalizedZeroNumbers(data)) }
            catch { throw APIUsageError.message(Self.decodingFailure(error, data: data)) }
            buckets += page.data
            if !page.has_more { return Self.aggregate(buckets, query: query) }
            guard let next = page.next_page, !next.isEmpty, !cursors.contains(next) else { throw APIUsageError.message("官方分页游标异常，未展示不完整的汇总。") }
            cursors.insert(next); cursor = next
        }
        throw APIUsageError.message("分页数量超出限制，请缩短起算范围。")
    }
    private func outcome(path: String, query: APIQuery, key: String) async -> Result<APIUsageData, Error> {
        do { return .success(try await read(path: path, query: query, key: key)) } catch { return .failure(error) }
    }
    public func report(query: APIQuery, budget: APIBudget?, key: String, includeCosts: Bool = true) async -> APIReport {
        async let usage = outcome(path: "usage/completions", query: query, key: key)
        async let costs: Result<APIUsageData, Error>? = includeCosts ? outcome(path: "costs", query: query, key: key) : nil
        // Total budget always uses all organization costs from its own start date.
        async let budgetResult: Result<APIUsageData, Error>? = budgetOutcome(budget: includeCosts ? budget : nil, end: query.end, key: key)
        let (u, c, b) = await (usage, costs, budgetResult)
        return APIReport(query: query, usage: try? u.get(), costs: try? c?.get(), budget: budget, budgetCosts: try? b?.get(), usageError: u.failureMessage, costsError: c?.failureMessage, budgetError: b?.failureMessage, fetchedAt: Date())
    }
    private func budgetOutcome(budget: APIBudget?, end: Date, key: String) async -> Result<APIUsageData, Error>? {
        guard let budget else { return nil }
        do { return await outcome(path: "costs", query: try APIQuery(start: budget.start, end: end), key: key) }
        catch { return .failure(error) }
    }
    public func projects(key: String) async throws -> [APIProject] {
        struct Page: Decodable { let data: [APIProject]; let has_more: Bool; let last_id: String? }
        var projects: [APIProject] = [], after: String?, seen = Set<String>()
        for _ in 0..<100 {
            var url = URLComponents(string: "https://api.openai.com/v1/organization/projects")!
            url.queryItems = [URLQueryItem(name: "limit", value: "100")]
            if let after { url.queryItems?.append(URLQueryItem(name: "after", value: after)) }
            let data = try await request(url: url.url!, key: key)
            let page = try JSONDecoder().decode(Page.self, from: data)
            projects += page.data
            if !page.has_more { return projects }
            guard let last = page.last_id, !seen.contains(last) else { throw APIUsageError.message("项目分页异常。请直接填写项目 ID。") }
            seen.insert(last); after = last
        }
        throw APIUsageError.message("项目数量超过读取限制，请直接填写项目 ID。")
    }
    private func request(url: URL, key: String) async throws -> Data {
        let credential = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !credential.isEmpty, credential.count <= 1024, credential.utf8.allSatisfy({ (33...126).contains($0) }) else { throw APIUsageError.message("请填写有效的 Admin API Key。") }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.setValue("Bearer " + credential, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response): (Data, URLResponse)
        do { (data, response) = try await session.data(for: request, delegate: RejectRedirect()) }
        catch is CancellationError { throw CancellationError() }
        catch { throw APIUsageError.message("无法连接官方 API，请检查网络或系统代理后重试。") }
        guard let http = response as? HTTPURLResponse else { throw APIUsageError.message("官方接口响应异常。") }
        guard (200..<300).contains(http.statusCode) else { throw APIUsageError.message(Self.errorMessage(status: http.statusCode, data: data)) }
        return data
    }
    public static func errorMessage(status: Int, data: Data) -> String {
        struct Envelope: Decodable { struct Detail: Decodable { let param: String?; let code: String? }; let error: Detail? }
        let detail = try? JSONDecoder().decode(Envelope.self, from: data).error
        switch status {
        case 400:
            if detail?.param?.contains("project") == true { return "项目筛选无效：填写完整 proj_… 项目 ID，或留空查询整个组织。" }
            return "查询参数被拒绝（HTTP 400），请检查项目 ID 和日期；无需反复更换密钥。"
        case 401: return "密钥无效或已失效，请检查 OpenAI API Platform 的 Admin API Key。"
        case 403: return "没有读取权限：请检查该组织 Admin Key 的用量／费用读取权限。"
        case 429: return "官方接口限流，请稍后刷新。"
        default: return "官方接口返回 HTTP \(status)，请稍后刷新。"
        }
    }
    public static func decodeFixture(_ data: Data, query: APIQuery) throws -> APIUsageData {
        aggregate(try JSONDecoder().decode(APIPage.self, from: normalizedZeroNumbers(data)).data, query: query)
    }
    fileprivate static func exactZero(_ token: String) -> Bool {
        let mantissa = token.split(whereSeparator: { $0 == "e" || $0 == "E" }).first ?? ""
        let digits = mantissa.filter(\.isNumber)
        return !digits.isEmpty && digits.allSatisfy { $0 == "0" }
    }
    /// JSON zero has no scale limit. Foundation rejects e.g. 0E-1000026 even though
    /// its value is exactly zero. Canonicalize only proven zero numeric tokens,
    /// leaving strings and all nonzero numbers unchanged (never round underflow to zero).
    private static func normalizedZeroNumbers(_ data: Data) -> Data {
        let bytes = Array(data)
        var result = Data(); result.reserveCapacity(bytes.count)
        var i = 0, quoted = false, escaped = false
        while i < bytes.count {
            let byte = bytes[i]
            if quoted {
                result.append(byte)
                if escaped { escaped = false }
                else if byte == 92 { escaped = true }
                else if byte == 34 { quoted = false }
                i += 1; continue
            }
            if byte == 34 { quoted = true; result.append(byte); i += 1; continue }
            if byte == 45 || (48...57).contains(byte) {
                let start = i; i += 1
                while i < bytes.count && ((48...57).contains(bytes[i]) || [43,45,46,69,101].contains(bytes[i])) { i += 1 }
                let token = String(decoding: bytes[start..<i], as: UTF8.self)
                if token.range(of: #"^-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?$"#, options: .regularExpression) != nil, exactZero(token) {
                    result.append(48)
                } else { result.append(contentsOf: bytes[start..<i]) }
                continue
            }
            result.append(byte); i += 1
        }
        return result
    }
    private static func decodingFailure(_ error: Error, data: Data) -> String {
        let context: DecodingError.Context
        switch error {
        case DecodingError.typeMismatch(_, let value), DecodingError.valueNotFound(_, let value), DecodingError.dataCorrupted(let value): context = value
        case DecodingError.keyNotFound(_, let value): context = value
        default: return "官方用量数据格式无法解析，未生成不完整汇总。"
        }
        // Schema names and JSON types only: never expose response values or credentials.
        let allowed = Set(["data", "has_more", "next_page", "results", "start_time", "model", "input_tokens", "output_tokens", "input_cached_tokens", "num_model_requests", "amount", "currency", "value", "line_item"])
        let path = context.codingPath.map { key in key.intValue.map { "[\($0)]" } ?? (allowed.contains(key.stringValue) ? key.stringValue : "字段") }.joined(separator: ".")
        var node: Any? = try? JSONSerialization.jsonObject(with: data)
        for key in context.codingPath {
            if let index = key.intValue, let array = node as? [Any], array.indices.contains(index) { node = array[index] }
            else { node = (node as? [String: Any])?[key.stringValue] }
        }
        let kind: String
        if node is NSNull { kind = "null" }
        else if node is String { kind = "字符串" }
        else if node is [String: Any] { kind = "对象" }
        else if node is [Any] { kind = "数组" }
        else if node is NSNumber { kind = "数值" }
        else { kind = "缺失或无效" }
        return "官方用量数据格式无法解析（\(path.isEmpty ? "响应" : path)：\(kind)），未生成不完整汇总。"
    }
    private static func aggregate(_ buckets: [APIBucket], query: APIQuery) -> APIUsageData {
        var result = APIUsageData(), days: [Date: APIDay] = [:], models: [String: APITokens] = [:], items: [String: APICostItem] = [:]
        var modelDays: [String: [Date: APITokens]] = [:]
        var day = APIQuery.calendar.startOfDay(for: query.start)
        while day < query.end { days[day] = APIDay(date: day, tokens: APITokens(), costs: [:]); day = day.addingTimeInterval(86400) }
        for bucket in buckets {
            guard bucket.start_time >= query.start.timeIntervalSince1970, bucket.start_time < query.end.timeIntervalSince1970 else { continue }
            let date = APIQuery.calendar.startOfDay(for: Date(timeIntervalSince1970: bucket.start_time))
            guard days[date] != nil else { continue }
            for row in bucket.results {
                var tokens = APITokens(); tokens.input = row.input_tokens ?? 0; tokens.output = row.output_tokens ?? 0; tokens.cached = row.input_cached_tokens ?? 0; tokens.calls = row.num_model_requests ?? 0
                tokens.textInput = row.input_text_tokens; tokens.imageInput = row.input_image_tokens
                tokens.cachedTextInput = row.input_cached_text_tokens; tokens.cachedImageInput = row.input_cached_image_tokens
                tokens.textOutput = row.output_text_tokens; tokens.imageOutput = row.output_image_tokens
                days[date]!.tokens.add(tokens)
                if row.num_model_requests != nil || row.input_tokens != nil || row.output_tokens != nil {
                    let model = row.model ?? "未标注模型"; models[model, default: APITokens()].add(tokens)
                    modelDays[model, default: [:]][date, default: APITokens()].add(tokens)
                }
                if let amount = row.amount, let value = amount.value {
                    let currency = amount.currency?.uppercased() ?? "UNKNOWN"
                    result.costs[currency, default: 0] += value; days[date]!.costs[currency, default: 0] += value
                    let name = row.line_item ?? "未标注费用项目", id = currency + ":" + name
                    if items[id] == nil { items[id] = APICostItem(name: name, currency: currency, value: 0) }
                    items[id]!.value += value
                }
            }
        }
        result.days = days.values.sorted { $0.date < $1.date }
        for (model, values) in modelDays {
            result.modelDays[model] = result.days.map { APIDay(date: $0.date, tokens: values[$0.date] ?? APITokens(), costs: [:]) }
        }
        result.models = models.map { APIModelUsage(id: $0.key, tokens: $0.value) }.sorted { $0.tokens.total > $1.tokens.total }
        result.costItems = items.values.sorted { $0.value > $1.value }
        return result
    }
}
private final class RejectRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}
private extension Result where Failure == Error {
    var failureMessage: String? { if case .failure(let error) = self { return error.localizedDescription }; return nil }
}
