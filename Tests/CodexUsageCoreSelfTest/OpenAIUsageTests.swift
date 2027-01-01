import Foundation
import CodexUsageCore

private final class UsageFixtureProtocol: URLProtocol {
    static let lock = NSLock()
    static var responder: ((URLRequest) -> (Int, Data))?
    static var requests: [URLRequest] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.lock(); Self.requests.append(request); let handler = Self.responder; Self.lock.unlock()
        let (status, data) = handler!(request)
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data); client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private func waitForAPI<T>(_ operation: @escaping () async throws -> T) throws -> T {
    var result: Result<T, Error>?
    let task = Task { do { result = .success(try await operation()) } catch { result = .failure(error) } }
    let deadline = Date().addingTimeInterval(15)
    while result == nil && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
    guard let result else { task.cancel(); throw SelfTestError.failed("mock API request timed out") }
    return try result.get()
}

func runOpenAIUsageTests() throws {
    let start = Date(timeIntervalSince1970: 1767225600)
    let end = start.addingTimeInterval(3 * 86400)
    let query = try APIQuery(start: start, end: end, projectID: "proj_fixture")
    do { _ = try APIQuery(start: start, end: end, projectID: "Mathlatics"); throw SelfTestError.failed("project name accepted") }
    catch is APIUsageError {}
    do { _ = try APIQuery(start: start, end: end, projectID: "sk-proj-example"); throw SelfTestError.failed("API key accepted as project ID") }
    catch is APIUsageError {}
    let url = OpenAIUsageClient.url(path: "costs", query: query, group: "line_item", page: "next cursor")
    let params = Dictionary(uniqueKeysWithValues: URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!.map { ($0.name, $0.value ?? "") })
    try expect(params["project_ids"] == "proj_fixture" && params["page"] == "next cursor", "official query encodes filters and cursor")
    try expect(!url.absoluteString.contains("fixture-secret"), "credentials must not be in query URL")
    let emptyQuery = try APIQuery(start: start, end: end)
    try expect(!OpenAIUsageClient.url(path: "costs", query: emptyQuery, group: "line_item").absoluteString.contains("project_ids"), "empty project means whole organization")

    let usage = Data("""
    {"data":[{"start_time":1767225600,"results":[{"model":"model-a","input_tokens":100,"output_tokens":10,"input_cached_tokens":40,"num_model_requests":2},{"model":"model-a","input_tokens":20,"output_tokens":5,"num_model_requests":1}]}],"has_more":false,"next_page":null}
    """.utf8)
    let totals = try OpenAIUsageClient.decodeFixture(usage, query: query)
    try expect(totals.days.count == 3 && totals.days[1].tokens.calls == 0, "UTC missing days are filled")
    try expect(totals.total.input == 120 && totals.total.cached == 40 && totals.total.total == 135, "cached input is not counted twice")
    try expect(totals.models.count == 1 && totals.total.calls == 3, "model rows aggregate")
    try expect(totals.modelDays["model-a"]?.first?.tokens.total == 135, "model trend follows the model filter")
    let costs = Data("""
    {"data":[{"start_time":1767225600,"results":[{"line_item":"input","amount":{"currency":"usd","value":0.1}},{"line_item":"input","amount":{"currency":"usd","value":0.2}},{"line_item":"refund","amount":{"currency":"eur","value":-0.05}}]}],"has_more":false}
    """.utf8)
    let costTotals = try OpenAIUsageClient.decodeFixture(costs, query: query)
    try expect(costTotals.costs["USD"] == Decimal(string: "0.3") && costTotals.costs["EUR"] == Decimal(string: "-0.05"), "costs use decimal arithmetic and preserve currencies")
    let stringCosts = Data(#"{"data":[{"start_time":1767225600,"results":[{"amount":{"currency":"usd","value":"0.0000000001234567890123456789"}},{"amount":{"currency":"usd","value":"1.23e-5"}}]}],"has_more":false}"#.utf8)
    let stringTotals = try OpenAIUsageClient.decodeFixture(stringCosts, query: query)
    try expect(stringTotals.costs["USD"] == Decimal(string: "0.0000123001234567890123456789"), "string and scientific monetary values retain Decimal precision")
    let liveShapeCosts = Data(#"{"data":[{"start_time":1767225600,"results":[{"amount":{"currency":"usd","value":0E-6176}},{"amount":{"currency":"usd","value":0.0004937500000000000000000000000000000}},{"amount":{"currency":"usd","value":0E-6176}},{"amount":{"currency":"usd","value":0.0003422000000000000000000000000000000}},{"amount":{"currency":"usd","value":0.006146000000000000000000000000000000}}]}],"has_more":false}"#.utf8)
    let liveShape = try OpenAIUsageClient.decodeFixture(liveShapeCosts, query: query)
    try expect(liveShape.costs["USD"] == Decimal(string: "0.00698195"), "actual Costs numeric representation with 0E-6176 aggregates exactly")
    let scaledZeroCosts = Data(#"{"data":[{"start_time":1767225600,"results":[{"line_item":"literal 0E-1000026 and \"quotes\"","amount":{"currency":"usd","value":0E-1000026}},{"amount":{"currency":"usd","value":-0.000E+999999}},{"amount":{"currency":"usd","value":"0E-1000026"}},{"amount":{"currency":"usd","value":0.01}}]}],"has_more":false}"#.utf8)
    let zeroTotals = try OpenAIUsageClient.decodeFixture(scaledZeroCosts, query: query)
    try expect(zeroTotals.costs["USD"] == Decimal(string: "0.01"), "zero with an extreme exponent is exactly zero, while real costs are preserved")
    try expect(zeroTotals.costItems.contains { $0.name == #"literal 0E-1000026 and "quotes""# }, "numeric normalization never changes quoted strings")
    let underflow = Data(#"{"data":[{"start_time":1767225600,"results":[{"amount":{"currency":"usd","value":1E-1000}}]}],"has_more":false}"#.utf8)
    var underflowRejected = false
    do { _ = try OpenAIUsageClient.decodeFixture(underflow, query: query) } catch { underflowRejected = true }
    try expect(underflowRejected, "nonzero underflow must fail rather than silently become zero")
    for invalid in ["secret-not-a-number", "0.12garbage", "NaN", "Infinity", "", " 1.2"] {
        let raw = #"{"data":[{"start_time":1767225600,"results":[{"amount":{"currency":"usd","value":""# + invalid + #""}}]}],"has_more":false}"#
        var rejected = false
        do { _ = try OpenAIUsageClient.decodeFixture(Data(raw.utf8), query: query) } catch { rejected = true }
        try expect(rejected, "malformed string amounts must not become zero or partial numbers")
    }
    let budget = APIBudget(totalUSD: 100, start: start)
    try expect(budget.remaining(spent: 120) == -20 && budget.fraction(spent: 120) == 1, "overspending remains visible with bounded progress")
    try expect(budget.remaining(spent: 30) == 70 && budget.fraction(spent: 30) == 0.3, "budget subtraction")
    let suite = "OpenAIUsageTest." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    var preferences = APIPreferences(); preferences.budget = budget; preferences.projectID = "proj_fixture"; preferences.period = .month
    preferences.save(to: defaults)
    try expect(APIPreferences.load(from: defaults) == preferences, "budget and source preferences survive restart")
    try expect(!String(data: defaults.data(forKey: APIPreferences.storageKey)!, encoding: .utf8)!.contains("key"), "preferences have no secret field")
    let detail = Data("{\"error\":{\"param\":\"project_ids\",\"message\":\"fixture-secret\"}}".utf8)
    try expect(OpenAIUsageClient.errorMessage(status: 400, data: detail).contains("proj_"), "bad project gets actionable error")
    try expect(!OpenAIUsageClient.errorMessage(status: 400, data: detail).contains("fixture-secret"), "upstream error text is not disclosed")

    let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [UsageFixtureProtocol.self]
    let session = URLSession(configuration: config)
    defer { session.invalidateAndCancel() }
    let client = OpenAIUsageClient(session: session)
    UsageFixtureProtocol.requests = []
    UsageFixtureProtocol.responder = { request in
        let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems ?? []
        if request.url!.path.contains("completions") {
            if items.contains(where: { $0.name == "page" }) { return (200, usage) }
            return (200, Data("{\"data\":[],\"has_more\":true,\"next_page\":\"page-2\"}".utf8))
        }
        return (200, costs)
    }
    let report = try waitForAPI { await client.report(query: query, budget: budget, key: "fixture-secret") }
    try expect(report.usage?.total.calls == 3 && report.costs != nil && report.budgetCosts != nil, "independent API components and pagination complete")
    let requests = UsageFixtureProtocol.requests
    let budgetRequests = requests.filter { $0.url!.path.hasSuffix("/costs") && !$0.url!.absoluteString.contains("project_ids") }
    try expect(budgetRequests.count == 1, "total budget ignores current project filter")
    try expect(requests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-secret" }, "requests authenticate in headers only")

    UsageFixtureProtocol.responder = { request in request.url!.path.contains("completions") ? (403, Data("{}".utf8)) : (200, costs) }
    let partial = try waitForAPI { await client.report(query: query, budget: nil, key: "fixture-secret") }
    try expect(partial.usage == nil && partial.usageError != nil && partial.costs != nil, "permission failure is unavailable rather than false zero")
    UsageFixtureProtocol.responder = { request in
        let hasPage = request.url!.absoluteString.contains("page=")
        return hasPage ? (400, detail) : (200, Data("{\"data\":[],\"has_more\":true,\"next_page\":\"page-2\"}".utf8))
    }
    do { _ = try waitForAPI { try await client.read(path: "costs", query: query, key: "fixture-secret") }; throw SelfTestError.failed("incomplete pagination accepted") }
    catch is APIUsageError {}
    UsageFixtureProtocol.requests = []
    UsageFixtureProtocol.responder = { _ in (200, usage) }
    let usageOnly = try waitForAPI { await client.report(query: query, budget: budget, key: "fixture-secret", includeCosts: false) }
    try expect(usageOnly.usage != nil && usageOnly.costs == nil && usageOnly.budgetCosts == nil && usageOnly.costsError == nil, "estimate mode skips billing and budget requests")
    try expect(UsageFixtureProtocol.requests.allSatisfy { $0.url!.path.hasSuffix("/usage/completions") }, "estimate refresh never requests Costs")
    let estimateFixture = Data(#"{"data":[{"start_time":1767225600,"results":[{"model":"gpt-6-luna","input_tokens":1000000,"input_cached_tokens":400000,"output_tokens":200000,"num_model_requests":2},{"model":"gpt-6.2-sol","input_tokens":1000000,"input_cached_tokens":500000,"output_tokens":100000,"num_model_requests":1}]},{"start_time":1767312000,"results":[{"model":"gpt-6-luna","input_tokens":1000000,"input_cached_tokens":1000000,"output_tokens":0,"num_model_requests":1}]}],"has_more":false}"#.utf8)
    var pricedUsage = try OpenAIUsageClient.decodeFixture(estimateFixture, query: query)
    let estimate = APICostEstimate(usage: pricedUsage)
    try expect(estimate.totalUSD == Decimal(string: "2.224"), "mixed models and cached input are priced separately without double counting")
    try expect(estimate.data.days.reduce(Decimal(0)) { $0 + ($1.costs["USD"] ?? 0) } == estimate.totalUSD, "daily estimates sum exactly to period total")
    try expect(estimate.data.costItems.count == 2 && !estimate.isPartial, "model cost breakdown is complete")
    try expect(APITokenPrice.lookup("gpt-4.1-mini-2025-04-14") != nil && APITokenPrice.lookup("gpt-6-luna-custom") == nil, "only dated snapshots inherit prices, custom names remain unknown")
    pricedUsage.models.append(APIModelUsage(id: "unknown-model", tokens: APITokens()))
    let partialEstimate = APICostEstimate(usage: pricedUsage)
    try expect(partialEstimate.isPartial && partialEstimate.totalUSD == estimate.totalUSD && partialEstimate.unpricedModels == ["unknown-model"], "unknown model produces explicitly partial estimate")
    let allUnknown = APICostEstimate(usage: totals)
    try expect(allUnknown.totalUSD == nil && allUnknown.data.days.isEmpty, "all unknown models never display a false zero cost or chart")
    let empty = try OpenAIUsageClient.decodeFixture(Data(#"{"data":[],"has_more":false}"#.utf8), query: query)
    try expect(APICostEstimate(usage: empty).totalUSD == 0, "successful empty usage is a true zero")
    var invalidTokens = APITokens(); invalidTokens.input = 10; invalidTokens.cached = 11
    try expect(APITokenPrice.lookup("gpt-6-luna")!.cost(invalidTokens) == nil, "invalid cache totals must not undercharge")
    let creditBaseline = OfficialCreditSnapshot(organization: "Fixture", grants: [OfficialCreditGrant(received: "2026-01-01", state: "Available", remainingUSD: 50, totalUSD: 100, expires: nil)], checkedAt: start.addingTimeInterval(90), origin: .verifiedRecord)
    let windows = try OfficialCreditEstimate.windows(since: creditBaseline.checkedAt, end: end)
    try expect(windows.count == 2 && windows[0].query.start == start.addingTimeInterval(120) && windows[0].width == "1m" && windows[1].width == "1d", "credit queries exclude the sync minute and split at midnight")
    try expect(windows[0].query.end == windows[1].query.start && windows.allSatisfy { $0.query.projectID.isEmpty }, "credit windows never overlap and ignore project filters")
    let emptyWindows = try OfficialCreditEstimate.windows(since: end, end: end)
    try expect(emptyWindows.isEmpty, "no spending range immediately after sync")
    UsageFixtureProtocol.requests = []
    UsageFixtureProtocol.responder = { request in
        let params = Dictionary(uniqueKeysWithValues: URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!.map { ($0.name, $0.value ?? "") })
        let timestamp = Int(params["start_time"]!)!
        let payload = "{\"data\":[{\"start_time\":\(timestamp - 60),\"results\":[{\"model\":\"gpt-6-luna\",\"input_tokens\":9000000}]},{\"start_time\":\(timestamp),\"results\":[{\"model\":\"gpt-6-luna\",\"input_tokens\":1000000,\"output_tokens\":0}]}],\"has_more\":false}"
        return (200, Data(payload.utf8))
    }
    let balance = try waitForAPI { try await client.creditEstimate(baseline: creditBaseline, end: end, key: "fixture-secret") }
    try expect(balance.spentUSD == Decimal(string: "0.2") && balance.remainingUSD == Decimal(string: "49.8"), "balance deducts only post-sync usage from baseline")
    let again = try waitForAPI { try await client.creditEstimate(baseline: creditBaseline, end: end, key: "fixture-secret") }
    try expect(again == balance, "repeated refresh is idempotent rather than repeated subtraction")
    try expect(UsageFixtureProtocol.requests.allSatisfy { !$0.url!.absoluteString.contains("project_ids") && !$0.url!.path.hasSuffix("/costs") }, "balance queries all organization usage without Costs calls")
    let minuteURL = UsageFixtureProtocol.requests.first!.url!
    try expect(minuteURL.absoluteString.contains("bucket_width=1m") && minuteURL.absoluteString.contains("limit=1440"), "minute query uses the supported full-day page limit")
    let exhausted = OfficialCreditEstimate(baseline: creditBaseline, spentUSD: 150, unpricedModels: [], fetchedAt: end)
    try expect(exhausted.remainingUSD == 0 && exhausted.spentUSD == 150, "balance bar clamps at zero while preserving estimated overspend")
    let restoredBalance = try JSONDecoder().decode(OfficialCreditEstimate.self, from: JSONEncoder().encode(balance))
    try expect(restoredBalance == balance, "estimate survives restart with its exact baseline")
    let incomplete = OfficialCreditEstimate(baseline: creditBaseline, spentUSD: 1, unpricedModels: ["unknown"], fetchedAt: end)
    try expect(!incomplete.isComplete, "unknown models prevent presenting a complete estimated balance")
    let imageFixture = Data(#"{"data":[{"start_time":1767225600,"results":[{"model":"gpt-image-2.5-flare","input_tokens":31,"input_text_tokens":31,"input_image_tokens":0,"input_cached_tokens":0,"input_cached_text_tokens":0,"input_cached_image_tokens":0,"output_tokens":196,"output_text_tokens":0,"output_image_tokens":196,"num_model_requests":1}]}],"has_more":false}"#.utf8)
    let imageUsage = try OpenAIUsageClient.decodeFixture(imageFixture, query: query)
    let imageEstimate = APICostEstimate(usage: imageUsage)
    try expect(imageEstimate.totalUSD == Decimal(string: "0.006035") && !imageEstimate.isPartial, "actual image usage prices text input and image output separately")
    try expect(imageEstimate.data.days.reduce(Decimal(0)) { $0 + ($1.costs["USD"] ?? 0) } == imageEstimate.totalUSD, "image cost daily breakdown matches total")
    var imageTokens = imageUsage.total
    imageTokens.input = 150; imageTokens.textInput = 100; imageTokens.imageInput = 50
    imageTokens.cached = 30; imageTokens.cachedTextInput = 20; imageTokens.cachedImageInput = 10
    try expect(APITokenPrice.cost(imageTokens, model: "gpt-image-2.5-flare") == Decimal(string: "0.006645"), "cached image and text input use their separate rates")
    imageTokens.imageInput = nil
    try expect(APITokenPrice.cost(imageTokens, model: "gpt-image-2.5-flare") == nil, "missing image modality breakdown is unpriced, never assumed text or free")
    var mixedImages = imageUsage
    mixedImages.models.append(APIModelUsage(id: "future-model", tokens: APITokens()))
    let mixedImageEstimate = APICostEstimate(usage: mixedImages)
    try expect(mixedImageEstimate.totalUSD == imageEstimate.totalUSD && mixedImageEstimate.unpricedModels == ["future-model"], "unknown models retain the priced subtotal")
    UsageFixtureProtocol.responder = nil
    print("OpenAI usage checks passed: UTC, project validation, decimal costs, budget scope, pagination, permissions and secret redaction")
}
