import AppKit
import CodexUsageCore
import Security
import LocalAuthentication
import SwiftUI

enum AdminKeychain {
    static let service = "com.leocyan.CodexUsageBar.OpenAIAdmin"
    static var query: [String: Any] { [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: "organization-admin"] }
    static func read(allowInteraction: Bool = false) throws -> String? {
        var attributes = query
        attributes[kSecReturnData as String] = true
        attributes[kSecMatchLimit as String] = kSecMatchLimitOne
        let context = LAContext(); context.interactionNotAllowed = !allowInteraction
        attributes[kSecUseAuthenticationContext as String] = context
        // Legacy login-keychain ACLs ignore LAContext's no-UI flag after ad-hoc
        // updates. Also disable the legacy prompt for unattended startup.
        var previouslyAllowed: DarwinBoolean = true
        SecKeychainGetUserInteractionAllowed(&previouslyAllowed)
        if !allowInteraction { SecKeychainSetUserInteractionAllowed(false) }
        defer { if !allowInteraction { SecKeychainSetUserInteractionAllowed(previouslyAllowed.boolValue) } }
        var data: CFTypeRef?
        let status = SecItemCopyMatching(attributes as CFDictionary, &data)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let bytes = data as? Data else { throw error(status) }
        return String(data: bytes, encoding: .utf8)
    }
    static func save(_ key: String) throws {
        let data = Data(key.utf8)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let add = SecItemAdd(item as CFDictionary, nil)
            guard add == errSecSuccess else { throw error(add) }
        } else if status != errSecSuccess { throw error(status) }
    }
    static func delete() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw error(status) }
    }
    static func error(_ status: OSStatus) -> Error {
        APIUsageError.message("无法访问用量工具的钥匙串项目（\(status)）。可取消记住密钥后仅在本次运行中使用。")
    }
}

@MainActor final class OfficialAPIStore: ObservableObject {
    let credits = OfficialCreditsStore()
    @Published private(set) var preferences = APIPreferences.load()
    @Published private(set) var report: APIReport?
    @Published private(set) var isRefreshing = false
    @Published private(set) var error: String?
    @Published private(set) var hasKey = false
    @Published private(set) var remembered = false
    @Published private(set) var canRestoreSavedKey = false
    @Published private(set) var isRestoringKey = false
    @Published private(set) var isDemo = false
    @Published var selectedModel = ""
    @Published var chartMetric = "费用"
    private var key = ""
    private var revision = 0
    private var task: Task<Void, Never>?
    private let client = OpenAIUsageClient()
    private var settingsWindow: NSWindow?
    private var detailsWindow: NSWindow?
    private var lastAttempt: Date?
    private var refreshTimer: Timer?
    private var creditTask: Task<Void, Never>?
    private var creditAttempt: Date?

    init() {
        preferences.budget = nil
        credits.onSnapshotChange = { [weak self] in self?.refreshCreditEstimate(force: true) }
        // A saved key is only present after the user opts in through this app.
        Task { [weak self] in
            let result = await Task.detached(priority: .utility) { Result { try AdminKeychain.read() } }.value
            guard let self, self.revision == 0, !self.hasKey else { return }
            switch result {
            case .success(let saved):
                if let saved, !saved.isEmpty { self.key = saved; self.hasKey = true; self.remembered = true; self.refresh() }
            case .failure:
                self.canRestoreSavedKey = true
                self.error = "macOS 尚未允许新版读取已存密钥，请点击恢复已保存连接并允许钥匙串访问。原额度记录仍保留。"
            }
        }
    }
    func restoreSavedConnection() {
        guard !isRestoringKey, !hasKey else { return }
        isRestoringKey = true
        let mine = revision
        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) { Result { try AdminKeychain.read(allowInteraction: true) } }.value
            guard let self else { return }
            self.isRestoringKey = false
            guard mine == self.revision, !self.hasKey else { return }
            switch result {
            case .success(let saved):
                guard let saved, !saved.isEmpty else { self.error = "没有找到已保存密钥，请在设置中连接。"; return }
                self.key = saved; self.hasKey = true; self.remembered = true
                self.canRestoreSavedKey = false; self.error = nil; self.refresh(force: true)
            case .failure(let error): self.error = error.localizedDescription
            }
        }
    }
    func configure(newKey: String, remember: Bool, preferences value: APIPreferences) throws {
        let credential = newKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolved = credential.isEmpty ? key : credential
        guard !resolved.isEmpty, resolved.utf8.allSatisfy({ (33...126).contains($0) }), resolved.count <= 1024 else { throw APIUsageError.message("请输入有效的 Admin API Key。") }
        _ = try APIQuery(start: value.period.start(now: Date()), end: Date(), projectID: value.projectID)
        var value = value
        value.budget = nil
        if remember { try AdminKeychain.save(resolved) }
        else if remembered { try AdminKeychain.delete() }
        if resolved != key { creditTask?.cancel(); creditTask = nil; creditAttempt = nil; credits.clearEstimate() }
        invalidate()
        key = resolved; hasKey = true; remembered = remember; canRestoreSavedKey = false
        preferences = value; preferences.save(); selectedModel = ""
        refresh(force: true)
    }
    func forget() {
        do { try AdminKeychain.delete() }
        catch { self.error = error.localizedDescription; return }
        creditTask?.cancel(); creditTask = nil; creditAttempt = nil; credits.clearEstimate()
        invalidate(); key = ""; hasKey = false; remembered = false; error = nil
    }
    private func invalidate() {
        revision += 1; task?.cancel(); task = nil; refreshTimer?.invalidate(); refreshTimer = nil
        isRefreshing = false; report = nil; lastAttempt = nil; isDemo = false
    }
    func setPeriod(_ period: APIPeriod) {
        guard preferences.period != period else { return }
        if !hasKey && !isDemo {
            preferences.period = period; preferences.save(); return
        }
        if isDemo { preferences.period = period; showDemo(); return }
        invalidate(); preferences.period = period; preferences.save(); refresh(force: true)
    }
    func refresh(force: Bool = false) {
        if isDemo { if force { showDemo() }; return }
        credits.reload()
        refreshCreditEstimate(force: force)
        guard hasKey, !isRefreshing else { return }
        if !force, let lastAttempt, Date().timeIntervalSince(lastAttempt) < 300 { return }
        let now = Date(), config = preferences, mine = revision, credential = key
        let query: APIQuery
        do { query = try APIQuery(start: config.period.start(now: now), end: now, projectID: config.projectID) }
        catch { self.error = error.localizedDescription; return }
        isRefreshing = true; lastAttempt = now
        task = Task { [weak self, client] in
            let result = await client.report(query: query, budget: nil, key: credential, includeCosts: false)
            guard let self, !Task.isCancelled, mine == self.revision else { return }
            // Keep each successful component only within the same project, period and UTC date.
            let previous = self.report
            let matches = previous?.query.projectID == query.projectID && previous?.query.start == query.start
            self.report = APIReport(query: query,
                usage: result.usage ?? (matches ? previous?.usage : nil),
                costs: (result.usage ?? (matches ? previous?.usage : nil)).map { APICostEstimate(usage: $0).data },
                budget: result.budget,
                budgetCosts: result.budgetCosts ?? (previous?.budget == result.budget ? previous?.budgetCosts : nil),
                usageError: result.usageError, costsError: result.costsError, budgetError: result.budgetError, fetchedAt: result.fetchedAt)
            self.error = nil; self.isRefreshing = false
            self.refreshTimer?.invalidate()
            self.refreshTimer = Timer.scheduledTimer(withTimeInterval: 300, repeats: false) { [weak self] _ in
                Task { @MainActor in self?.refresh(force: true) }
            }
        }
    }
    private func refreshCreditEstimate(force: Bool = false) {
        guard hasKey, !isDemo, creditTask == nil, let baseline = credits.snapshot else { return }
        if !force, let creditAttempt, Date().timeIntervalSince(creditAttempt) < 300 { return }
        creditAttempt = Date()
        let credential = key
        creditTask = Task { [weak self, client] in
            do {
                let estimate = try await client.creditEstimate(baseline: baseline, end: Date(), key: credential)
                guard let self, !Task.isCancelled, self.key == credential else { return }
                self.credits.apply(estimate)
            } catch {
                guard let self, !Task.isCancelled, self.key == credential, self.credits.snapshot == baseline else { return }
                self.credits.estimateFailed(error.localizedDescription)
            }
            guard let self, !Task.isCancelled else { return }
            self.creditTask = nil
            if self.credits.snapshot != baseline { self.creditAttempt = nil; self.refreshCreditEstimate(force: true) }
        }
    }
    func exitDemo() {
        guard isDemo else { return }
        invalidate(); preferences = APIPreferences.load(); preferences.budget = nil; selectedModel = ""
    }
    func showDemo() {
        guard !hasKey else { return }
        invalidate(); isDemo = true; selectedModel = ""
        let now = Date(), start = preferences.period.start(now: now)
        guard let query = try? APIQuery(start: start, end: now) else { return }
        var buckets: [[String: Any]] = []
        var date = start, i = 0
        while date < now {
            let calls = 3 + i * 2
            let tokens: [String: Any] = ["model": "gpt-4.1-mini", "input_tokens": calls * 1200, "output_tokens": calls * 300, "input_cached_tokens": calls * 400, "num_model_requests": calls]
            let cost: [String: Any] = ["line_item": "模型输入与输出（演示）", "amount": ["currency": "usd", "value": Double(calls) * 0.018]]
            buckets.append(["start_time": Int(date.timeIntervalSince1970), "results": [tokens, cost]])
            date = date.addingTimeInterval(86400); i += 1
        }
        if let data = try? JSONSerialization.data(withJSONObject: ["data": buckets, "has_more": false]),
           let result = try? OpenAIUsageClient.decodeFixture(data, query: query) {
            report = APIReport(query: query, usage: result, costs: APICostEstimate(usage: result).data, budget: nil, budgetCosts: nil, usageError: nil, costsError: nil, budgetError: nil, fetchedAt: now)
        }
    }
    func loadProjects(newKey: String) async throws -> [APIProject] {
        let entered = newKey.trimmingCharacters(in: .whitespacesAndNewlines)
        return try await client.projects(key: entered.isEmpty ? key : entered)
    }
    var costEstimate: APICostEstimate? { report?.usage.map { APICostEstimate(usage: $0) } }
    var estimateTitle: String { costEstimate?.isPartial == true ? "估算费用（部分）" : "估算费用" }
    var estimateValue: String { costEstimate?.totalUSD.map { apiCostMoney($0) } ?? (costEstimate == nil ? "—" : "未计价") }
    var estimateNote: String {
        let missing = costEstimate?.unpricedModels ?? []
        return missing.isEmpty ? "" : "未计价模型：" + missing.joined(separator: "、")
    }
    var filteredModels: [APIModelUsage] { (report?.usage?.models ?? []).filter { selectedModel.isEmpty || $0.id == selectedModel } }
    var tokens: APITokens { filteredModels.reduce(into: APITokens()) { $0.add($1.tokens) } }
    var errorLines: [String] {
        var values: [String] = []
        if let error { values.append(error) }
        if let value = report?.usageError { values.append("Token／调用：" + value + (report?.usage == nil ? "" : " · 上次数据")) }
        if let value = report?.costsError { values.append("费用：" + value + (report?.costs == nil ? "" : " · 上次数据")) }
        return values
    }
    func showSettings() {
        if settingsWindow == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 550, height: 650), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            window.title = "OpenAI API 设置"; window.isReleasedWhenClosed = false
            window.minSize = NSSize(width: 500, height: 600)
            window.contentViewController = NSHostingController(rootView: APISettingsView(store: self))
            window.setContentSize(NSSize(width: 550, height: 650))
            window.center(); settingsWindow = window
        }
        settingsWindow?.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
    }
    func closeSettings() { settingsWindow?.close(); settingsWindow = nil }
    func showDetails() {
        if detailsWindow == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 780, height: 680), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            window.title = "OpenAI API 用量详情"; window.isReleasedWhenClosed = false
            window.minSize = NSSize(width: 650, height: 650)
            window.contentViewController = NSHostingController(rootView: APIDetailsView(store: self))
            window.setContentSize(NSSize(width: 780, height: min(760, (NSScreen.main?.visibleFrame.height ?? 850) - 80)))
            window.center(); detailsWindow = window
        }
        detailsWindow?.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
    }
    func exportCSV() {
        guard let report, report.usage != nil || report.costs != nil else { return }
        let date = DateFormatter(); date.timeZone = TimeZone(secondsFromGMT: 0); date.dateFormat = "yyyy-MM-dd"
        let currency = Array(report.costs?.costs.keys ?? Dictionary<String, Decimal>().keys).sorted()
        var rows: [[String]] = [["来源", isDemo ? "演示数据，非真实用量" : "OpenAI 官方"], ["项目", report.query.projectID.isEmpty ? "整个组织" : report.query.projectID], ["时区", "UTC"], ["用量范围", "Completions"], ["费用范围", "按模型 Token 估算，Standard 短上下文单价（2026-11-19），非账单"], ["未计价模型", estimateNote], ["查询时间", ISO8601DateFormatter().string(from: report.fetchedAt)], ["状态", errorLines.joined(separator: "；")], [], ["日期", "调用次数", "输入 Token", "输出 Token", "缓存命中 Token"] + currency.map { "估算费用 " + $0 }]
        let costs = Dictionary(uniqueKeysWithValues: (report.costs?.days ?? []).map { ($0.date, $0.costs) })
        let days = report.usage?.days ?? report.costs?.days ?? []
        rows += days.map { day in
            [date.string(from: day.date)] + (report.usage == nil ? Array(repeating: "", count: 4) : [String(day.tokens.calls), String(day.tokens.input), String(day.tokens.output), String(day.tokens.cached)]) + currency.map { NSDecimalNumber(decimal: costs[day.date]?[$0] ?? 0).stringValue }
        }
        rows += [[], ["模型", "调用次数", "输入 Token", "输出 Token", "缓存命中 Token", "估算费用 USD"]]
        for model in report.usage?.models ?? [] {
            let row: [String] = [model.id, String(model.tokens.calls), String(model.tokens.input), String(model.tokens.output), String(model.tokens.cached), APITokenPrice.cost(model.tokens, model: model.id).map { NSDecimalNumber(decimal: $0).stringValue } ?? "未计价"]
            rows.append(row)
        }
        let text = "\u{FEFF}" + rows.map { $0.map(Self.csvCell).joined(separator: ",") }.joined(separator: "\r\n")
        let panel = NSSavePanel(); panel.nameFieldStringValue = "\(isDemo ? "演示数据_" : "")OpenAI_用量_\(date.string(from: Date())).csv"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try text.write(to: url, atomically: true, encoding: .utf8) }
        catch { self.error = "CSV 导出失败：" + error.localizedDescription }
    }
    static func csvCell(_ value: String) -> String {
        let escaped = value.first.map { "=+-@\t\r".contains($0) } == true ? "'" + value : value
        return "\"" + escaped.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}

func apiCostMoney(_ amount: Decimal, currency: String = "USD") -> String {
    let formatter = NumberFormatter()
    formatter.numberStyle = .currency
    formatter.currencyCode = currency
    if currency == "USD" { formatter.currencySymbol = "$" }
    formatter.minimumFractionDigits = 2
    formatter.maximumFractionDigits = 2
    return formatter.string(from: NSDecimalNumber(decimal: amount)) ?? NSDecimalNumber(decimal: amount).stringValue
}

func apiMoney(_ amount: Decimal, currency: String = "USD") -> String {
    let formatter = NumberFormatter(); formatter.numberStyle = .currency; formatter.currencyCode = currency
    formatter.minimumFractionDigits = 2; formatter.maximumFractionDigits = 4
    return formatter.string(from: NSDecimalNumber(decimal: amount)) ?? NSDecimalNumber(decimal: amount).stringValue
}
func apiDate(_ date: Date) -> String {
    let formatter = DateFormatter(); formatter.timeZone = TimeZone(secondsFromGMT: 0); formatter.dateFormat = "yyyy-MM-dd"
    return formatter.string(from: date)
}
