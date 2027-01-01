import CodexUsageCore
import Charts
import SwiftUI

private enum APIModelField: String, CaseIterable, Identifiable {
    case model, calls, total, cost, input, output, cached
    var id: String { rawValue }
    var title: String {
        switch self {
        case .model: return "模型"
        case .calls: return "调用数"
        case .total: return "Token"
        case .input: return "输入"
        case .output: return "输出"
        case .cached: return "缓存"
        case .cost: return "估算费用"
        }
    }
    var weight: CGFloat {
        switch self {
        case .model: return 2.2
        case .total: return 1.6
        case .calls: return 0.85
        case .cost: return 1.1
        default: return 1
        }
    }
    var minimumWidth: CGFloat {
        switch self {
        case .model: return 88
        case .calls: return 38
        case .total: return 76
        case .input: return 72
        case .output: return 56
        case .cached: return 68
        case .cost: return 54
        }
    }
    func value(_ model: APIModelUsage) -> String {
        switch self {
        case .model: return model.id
        case .calls: return model.tokens.calls.formatted()
        case .total: return model.tokens.total.formatted()
        case .input: return model.tokens.input.formatted()
        case .output: return model.tokens.output.formatted()
        case .cached: return model.tokens.cached.formatted()
        case .cost: return APITokenPrice.cost(model.tokens, model: model.id).map { apiCostMoney($0) } ?? "未计价"
        }
    }
    func help(_ model: APIModelUsage) -> String {
        switch self {
        case .total: return "输入 \(model.tokens.input.formatted()) · 输出 \(model.tokens.output.formatted()) · 缓存输入 \(model.tokens.cached.formatted())（已包含在输入中）"
        case .input: return "输入 Token（包含缓存命中）：" + value(model)
        case .cached: return "缓存命中输入 Token（不重复计入总量）：" + value(model)
        case .cost: return "该模型在所选时段的估算费用：" + value(model)
        default: return title + "：" + value(model)
        }
    }
}

private func migrateAPICostColumn() {
    let defaults = UserDefaults.standard
    guard !defaults.bool(forKey: "openAICostColumn.v1") else { return }
    if let raw = defaults.string(forKey: "openAIFields.v1"), !raw.isEmpty, raw != "none" {
        var fields = raw.split(separator: ",").map(String.init)
        if !fields.contains("cost") { fields.insert("cost", at: fields.firstIndex(of: "total").map { $0 + 1 } ?? fields.count) }
        defaults.set(fields.joined(separator: ","), forKey: "openAIFields.v1")
    }
    if let raw = defaults.string(forKey: "openAIFieldOrder.v1"), !raw.isEmpty {
        var fields = raw.split(separator: ",").map(String.init)
        if !fields.contains("cost") { fields.insert("cost", at: fields.firstIndex(of: "total").map { $0 + 1 } ?? fields.count) }
        defaults.set(fields.joined(separator: ","), forKey: "openAIFieldOrder.v1")
    }
    defaults.set(true, forKey: "openAICostColumn.v1")
}

struct OfficialAPIPanel: View {
    @ObservedObject var store: OfficialAPIStore
    var showDetailsLink = true
    var showCreditCard = true
    @State private var filteringModels = false
    @State private var trendExpanded = false
    @AppStorage("openAIModelTokenDetails.v1") private var tokenDetails = false
    @AppStorage("openAIFields.v1") private var fieldsRaw = ""
    @AppStorage("openAIFieldOrder.v1") private var orderRaw = ""
    private var fieldOrder: [APIModelField] {
        let saved = orderRaw.split(separator: ",").compactMap { APIModelField(rawValue: String($0)) }
        return saved + APIModelField.allCases.filter { !saved.contains($0) }
    }
    private var enabledFields: [APIModelField] {
        if fieldsRaw.isEmpty { return tokenDetails ? [.model, .input, .output, .cached] : [.model, .calls, .total, .cost] }
        return fieldsRaw.split(separator: ",").compactMap { APIModelField(rawValue: String($0)) }
    }
    private var visibleFields: [APIModelField] { fieldOrder.filter { enabledFields.contains($0) } }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            CallPanelHeader(currentSource: "openai", refreshing: store.isRefreshing, allowsSwitching: showDetailsLink) {
                Button { store.showSettings() } label: { Image(systemName: "slider.horizontal.3") }.buttonStyle(.borderless).help("管理密钥、项目与 API 总额度").accessibilityLabel("定制 OpenAI API 显示")
                if showDetailsLink { CallDetailsButton { store.showDetails() } }
            }
            if store.isDemo {
                HStack {
                    Text("演示数据 · 非真实用量与余额").font(.caption.weight(.semibold)).foregroundStyle(.orange)
                    Spacer()
                    Button("退出演示") { store.exitDemo() }.buttonStyle(.borderless).font(.caption)
                }
            }
            if showCreditCard && !store.isDemo { OfficialCreditCard(store: store.credits) }
            if store.hasKey || store.isDemo {
                if let report = store.report {
                    CallMetricGrid(values: [
                        CallMetricValue(title: store.estimateTitle, value: store.estimateValue),
                        CallMetricValue(title: "调用数", value: report.usage == nil ? "—" : store.tokens.calls.formatted()),
                        CallMetricValue(title: "Token 总量", value: report.usage == nil ? "—" : store.tokens.total.formatted(.number.notation(.compactName)))
                    ])
                    if !visibleFields.contains(.model) {
                        HStack { modelHeader; Spacer() }
                    }
                    modelTable
                    if report.usage == nil { Text("模型用量未获取").font(.caption).foregroundStyle(.secondary) }
                    if !store.estimateNote.isEmpty { Text(store.estimateNote).font(.caption2).foregroundStyle(.secondary) }
                    if !store.filteredModels.isEmpty || report.costs?.costs.values.contains(where: { $0 != 0 }) == true {
                        DisclosureGroup("每日趋势", isExpanded: $trendExpanded) {
                            Picker("图表", selection: $store.chartMetric) { Text("估算费用").tag("费用"); Text("Token").tag("Token") }.pickerStyle(.segmented)
                            APITrend(store: store).frame(height: 65)
                        }.font(.caption2)
                    }
                    let scope = store.isDemo || store.preferences.projectID.isEmpty ? "整个组织" : (store.preferences.projectName.isEmpty ? store.preferences.projectID : store.preferences.projectName)
                    if store.filteredModels.count > 5 {
                        Text("显示前 5 个模型，完整数据见详情").font(.caption2).foregroundStyle(.secondary)
                    }
                    CallUpdatedRow(updated: report.fetchedAt, note: scope)
                } else { Text(store.isRefreshing ? "正在读取官方用量…" : "点击刷新以读取用量").font(.caption).foregroundStyle(.secondary) }
            } else {
                Text("连接官方账户，查看费用、Token 和总额度。").font(.caption).foregroundStyle(.secondary)
                if store.canRestoreSavedKey {
                    Button(store.isRestoringKey ? "正在恢复连接…" : "恢复已保存连接") { store.restoreSavedConnection() }
                        .buttonStyle(.bordered).disabled(store.isRestoringKey)
                }
                Button("配置 Admin API Key…") { store.showSettings() }.buttonStyle(.bordered)
                Button("体验演示数据") { store.showDemo() }.buttonStyle(.borderless).font(.caption)
            }
            ForEach(store.errorLines, id: \.self) { Text($0).font(.caption2).foregroundStyle(.orange).textSelection(.enabled) }
        }
        .modifier(CallPanelSurface())
        .onAppear { migrateAPICostColumn(); store.refresh() }
    }
    private var modelFilter: some View {
        let available = Array(Set((store.report?.usage?.models.map(\.id) ?? []) + (store.selectedModel.isEmpty ? [] : [store.selectedModel]))).sorted()
        return CallModelPicker(models: available, multiple: false, allSelected: store.selectedModel.isEmpty,
                               isSelected: { store.selectedModel == $0 }, toggle: { model in
            store.selectedModel = store.selectedModel == model ? "" : model
        }, reset: { store.selectedModel = "" }, done: { filteringModels = false }, note: "筛选调用数、Token 与模型明细；估算费用保留全部模型。")
    }
    private var modelHeader: some View {
        CallModelFilterHeader(summary: store.selectedModel.isEmpty ? "全部模型" : store.selectedModel, filtered: !store.selectedModel.isEmpty,
                              clear: { store.selectedModel = "" }, isPresented: $filteringModels) { modelFilter }
    }
    @ViewBuilder private var modelTable: some View {
        let fields = visibleFields
        if !fields.isEmpty {
            let available: CGFloat = 338
            let gaps = CGFloat(max(0, fields.count - 1)) * 5
            let minimum = fields.reduce(CGFloat(0)) { $0 + $1.minimumWidth } + gaps
            let tableWidth = max(available, minimum)
            let extra = tableWidth - minimum
            let weight = fields.reduce(CGFloat(0)) { $0 + $1.weight }
            let columns = fields.map { CallTableColumn(title: $0.title, width: $0.minimumWidth + extra * $0.weight / max(1, weight)) }
            let rows = store.filteredModels.prefix(5).map { model in
                CallTableRow(id: model.id, cells: fields.map { CallTableCell(text: $0.value(model), help: $0.help(model)) })
            }
            let table = CallDataTable(columns: columns, rows: rows, reservesStatusSpace: false, modelHeader: AnyView(modelHeader))
                .frame(width: tableWidth, alignment: .leading)
            if minimum > available {
                ScrollView(.horizontal) { table }
            } else {
                table
            }
        }
    }

}

struct APITrend: View {
    @ObservedObject var store: OfficialAPIStore
    var body: some View {
        let data = store.chartMetric == "费用" ? store.report?.costs : store.report?.usage
        if let data {
            if store.chartMetric == "费用", data.costs.keys.contains(where: { $0 != "USD" }) {
                Text("存在多币种，请在详情分别查看").font(.caption2).foregroundStyle(.secondary)
            } else {
                let days = store.chartMetric == "Token" && !store.selectedModel.isEmpty ? data.modelDays[store.selectedModel] ?? [] : data.days
                Chart(days) { day in
                    BarMark(x: .value("日期 UTC", day.date), y: .value(store.chartMetric, store.chartMetric == "费用" ? NSDecimalNumber(decimal: day.costs["USD"] ?? 0).doubleValue : Double(day.tokens.total)))
                        .foregroundStyle(.blue.gradient)
                }.chartXAxis(.hidden).chartYAxis(.hidden)
                .environment(\.calendar, APIQuery.calendar).environment(\.timeZone, TimeZone(secondsFromGMT: 0)!)
                .accessibilityLabel("\(store.chartMetric)每日趋势，详情可查看精确数值")
            }
        } else { Text("趋势未获取").font(.caption2).foregroundStyle(.secondary) }
    }
}

private struct APIFieldsSettings: View {
    @AppStorage("openAIModelTokenDetails.v1") private var tokenDetails = false
    @AppStorage("openAIFields.v1") private var fieldsRaw = ""
    @AppStorage("openAIFieldOrder.v1") private var orderRaw = ""
    private var fieldOrder: [APIModelField] {
        let saved = orderRaw.split(separator: ",").compactMap { APIModelField(rawValue: String($0)) }
        return saved + APIModelField.allCases.filter { !saved.contains($0) }
    }
    private var enabledFields: [APIModelField] {
        if fieldsRaw.isEmpty { return tokenDetails ? [.model, .input, .output, .cached] : [.model, .calls, .total, .cost] }
        return fieldsRaw.split(separator: ",").compactMap { APIModelField(rawValue: String($0)) }
    }
    private var visibleFields: [APIModelField] { fieldOrder.filter { enabledFields.contains($0) } }
    private func setFields(_ fields: [APIModelField]) { fieldsRaw = fields.isEmpty ? "none" : fields.map(\.rawValue).joined(separator: ",") }
    private func moveField(_ field: APIModelField, by offset: Int) {
        var order = fieldOrder
        guard let index = order.firstIndex(of: field), order.indices.contains(index + offset) else { return }
        order.swapAt(index, index + offset); orderRaw = order.map(\.rawValue).joined(separator: ",")
    }
    var body: some View {
        CallFieldsPicker(presets: [
            CallFieldPreset(title: "简洁", apply: { setFields([.model, .calls, .total, .cost]) }),
            CallFieldPreset(title: "Token 明细", apply: { setFields([.model, .input, .output, .cached]) }),
            CallFieldPreset(title: "输入／输出与费用", apply: { setFields([.model, .input, .output, .cost]) })
        ], count: fieldOrder.count, done: {}, showsDone: false) {
            ForEach(fieldOrder) { field in
                CallFieldRow(title: field.title, selected: Binding(get: { enabledFields.contains(field) }, set: { enabled in
                    var fields = enabledFields.filter { $0 != field }
                    if enabled { fields.append(field) }
                    setFields(fields)
                }), canMoveUp: fieldOrder.first != field, canMoveDown: fieldOrder.last != field,
                             moveUp: { moveField(field, by: -1) }, moveDown: { moveField(field, by: 1) })
            }
        }.onAppear { migrateAPICostColumn() }
    }
}

struct APISettingsView: View {
    @ObservedObject var store: OfficialAPIStore
    @State private var newKey = ""
    @State private var remember = false
    @State private var projectID = ""
    @State private var projectName = ""
    @State private var projects: [APIProject] = []
    @State private var loadingProjects = false
    @State private var error: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("OpenAI API 设置").font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 15) {
                    GroupBox("显示设置") {
                        VStack(alignment: .leading, spacing: 8) {
                            Picker("日期范围", selection: Binding(get: { store.preferences.period }, set: { store.setPeriod($0) })) {
                                ForEach(APIPeriod.allCases) { period in Text(period.title).tag(period) }
                            }
                            Text("日期范围与字段设置即时生效，自动保存。")
                                .font(.caption2).foregroundStyle(.secondary)
                            APIFieldsSettings()
                        }.padding(6)
                    }
                    GroupBox("连接") {
                        VStack(alignment: .leading, spacing: 9) {
                            SecureField(store.hasKey ? "Admin Key 已配置；留空沿用" : "输入 API Platform Admin API Key", text: $newKey)
                            Toggle("记住到 macOS 钥匙串，重启后自动查询", isOn: $remember)
                            Text("不开启则仅保留在本次运行的内存中。普通模型调用 Key 无法读取组织历史。").font(.caption).foregroundStyle(.secondary)
                            Link("创建管理密钥 ↗", destination: URL(string: "https://platform.openai.com/settings/organization/admin-keys")!)
                        }.padding(6)
                    }
                    GroupBox("项目筛选") {
                        VStack(alignment: .leading, spacing: 8) {
                            TextField("完整 proj_…；留空查看整个组织", text: $projectID).onChange(of: projectID) { _ in
                                projectName = projects.first(where: { $0.id == projectID })?.name ?? ""
                            }
                            HStack {
                                Button(loadingProjects ? "读取中…" : "读取项目列表") {
                                    loadingProjects = true
                                    Task {
                                        do { projects = try await store.loadProjects(newKey: newKey); error = nil }
                                        catch { self.error = "无法读取项目列表，可直接填写项目 ID。" + error.localizedDescription }
                                        loadingProjects = false
                                    }
                                }.disabled(loadingProjects)
                                if !projects.isEmpty {
                                    Picker("项目", selection: $projectID) {
                                        Text("整个组织").tag("")
                                        ForEach(projects) { Text($0.name).tag($0.id) }
                                    }.labelsHidden()
                                }
                            }
                            Text("项目名称、key_… 跟踪编号和 sk-… 密钥均不能作为项目 ID。").font(.caption).foregroundStyle(.secondary)
                        }.padding(6)
                    }
                    GroupBox("官方额度与到期时间") {
                        OfficialCreditSettings(store: store.credits).padding(6)
                    }
                    if let error { Text(error).font(.caption).foregroundStyle(.orange).textSelection(.enabled) }
                }
            }
            HStack {
                if store.hasKey { Button("清除密钥") { store.forget(); newKey = ""; remember = store.remembered }.foregroundStyle(.red) }
                Spacer()
                Button("取消") { store.closeSettings() }.keyboardShortcut(.cancelAction)
                Button("保存并查询") {
                    do {
                        var preferences = store.preferences
                        preferences.projectID = projectID.trimmingCharacters(in: .whitespacesAndNewlines); preferences.projectName = projectName
                        preferences.budget = nil
                        try store.configure(newKey: newKey, remember: remember, preferences: preferences)
                        newKey = ""; store.closeSettings()
                    } catch { self.error = error.localizedDescription }
                }.keyboardShortcut(.defaultAction)
            }
        }.padding(20).frame(minWidth: 450, minHeight: 550)
        .onAppear {
            remember = store.remembered; projectID = store.preferences.projectID; projectName = store.preferences.projectName
        }
    }
}

struct APIDetailsView: View {
    @ObservedObject var store: OfficialAPIStore
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("OpenAI API 用量详情").font(.headline)
                Spacer()
                Button("设置") { store.showSettings() }
                Button("刷新") { store.refresh(force: true) }.disabled(store.isRefreshing)
                Button("导出 CSV") { store.exportCSV() }.disabled(store.report?.usage == nil && store.report?.costs == nil)
            }
            OfficialAPIPanel(store: store, showDetailsLink: false)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Text("每日明细 · UTC · 当前项目全部模型").font(.subheadline.weight(.semibold))
                    HStack { Text("日期"); Spacer(); Text("调用 / 输入 / 输出 Token / 估算费用") }.font(.caption).foregroundStyle(.secondary)
                    let costs = Dictionary(uniqueKeysWithValues: (store.report?.costs?.days ?? []).map { ($0.date, $0.costs) })
                    ForEach(store.report?.usage?.days ?? store.report?.costs?.days ?? []) { day in
                        HStack {
                            Text(apiDate(day.date))
                            Spacer()
                            Text(store.report?.usage == nil ? "—" : "\(day.tokens.calls) / \(day.tokens.input) / \(day.tokens.output)")
                            Text(store.costEstimate?.totalUSD == nil ? "—" : (costs[day.date]?.keys.sorted().map { apiCostMoney(costs[day.date]![$0]!, currency: $0) }.joined(separator: " + ") ?? apiCostMoney(0)))
                        }.font(.caption).monospacedDigit()
                    }
                    Divider()
                    Text("全部模型").font(.subheadline.weight(.semibold))
                    ForEach(store.report?.usage?.models ?? []) { model in
                        HStack { Text(model.id); Spacer(); Text("\(model.tokens.calls) 次 · 输入 \(model.tokens.input) · 输出 \(model.tokens.output) · 缓存 \(model.tokens.cached)") }.font(.caption)
                    }
                    Divider()
                    Text("模型估算费用").font(.subheadline.weight(.semibold))
                    ForEach(store.report?.costs?.costItems ?? []) { item in HStack { Text(item.name); Spacer(); Text(apiCostMoney(item.value, currency: item.currency)) }.font(.caption) }
                    Text("费用根据历史用量，按普通输入、缓存输入与输出分别估算；缓存不重复计费。使用 2026-11-19 官方 Standard 短上下文单价，不含工具、缓存写入、长上下文及加速档位差价或折扣，非实际账单。用量可能延迟。" + (store.estimateNote.isEmpty ? "" : "\n" + store.estimateNote)).font(.caption2).foregroundStyle(.secondary)
                }
            }
        }.padding(18).frame(minWidth: 600, minHeight: 400)
    }
}
