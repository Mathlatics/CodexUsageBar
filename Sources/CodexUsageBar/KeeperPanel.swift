import SwiftUI
import AppKit
import CodexUsageCore

struct KeeperPanel: View {
    @EnvironmentObject private var store: UsageStore
    @State var customizing = false
    @State var filteringModels = false
    private var preferences: KeeperPreferences { store.keeperPreferences }
    private var matchingSnapshot: KeeperSnapshot? {
        guard let snapshot = store.keeperSnapshot,
              snapshot.period == preferences.period,
              snapshot.recentLimit == preferences.recentCount,
              snapshot.selectedModels == preferences.selectedModels else { return nil }
        return snapshot
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            CallPanelHeader(currentSource: "keeper", refreshing: store.isKeeperRefreshing) {
                Button { customizing.toggle() } label: {
                    Image(systemName: "slider.horizontal.3")
                }
                .buttonStyle(.borderless)
                .help("定制显示：布局、顺序与内容")
                .accessibilityLabel("定制 Keeper 显示")
                CallDetailsButton { NSWorkspace.shared.open(URL(string: "http://127.0.0.1:8080/")!) }
            }
            if customizing {
                customization
                if preferences.recentCount == 0 { modelHeader }
            }

            if preferences.recentFirst {
                recentCalls(matchingSnapshot)
                if let snapshot = matchingSnapshot { metrics(snapshot) }
            } else {
                if let snapshot = matchingSnapshot { metrics(snapshot) }
                recentCalls(matchingSnapshot)
            }
            if let snapshot = matchingSnapshot {
                CallUpdatedRow(updated: snapshot.fetchedAt, note: "\(snapshot.period == .today ? "本机日期" : "滚动时段") · 失败 \(snapshot.failureCount) 次")
            } else if store.keeperError == nil {
                Text("正在读取调用记录…").font(.caption).foregroundStyle(.secondary)
            }
            if let error = store.keeperError {
                Text(matchingSnapshot == nil ? error : "\(error) · 显示上次数据")
                    .font(.caption2).foregroundStyle(.orange)
            }
        }
        .modifier(CallPanelSurface())
    }

    @ViewBuilder private func metrics(_ snapshot: KeeperSnapshot) -> some View {
        let visible = preferences.metricOrder.filter { preferences.metrics.contains($0) }
        CallMetricGrid(values: visible.map { CallMetricValue(title: $0.title, value: metricValue($0, snapshot)) }, columns: preferences.resolvedCardColumns)
    }

    @ViewBuilder private func recentCalls(_ snapshot: KeeperSnapshot?) -> some View {
        if preferences.recentCount > 0 {
            if preferences.fields.count > 4 || !preferences.fields.contains(.model) {
                HStack { modelHeader; Spacer() }
            }
            let fields = preferences.fieldOrder.filter { preferences.fields.contains($0) }
            if fields.count <= 4 {
                CallDataTable(columns: fields.map { CallTableColumn(title: $0.title, width: columnWidth($0, fields)) }, rows: (snapshot?.recent ?? []).map { call in
                    CallTableRow(id: String(call.id), cells: fields.map { CallTableCell(text: tableValue($0, call), help: "\($0.title)：\(fieldValue($0, call))") }, failed: call.failed)
                }, showsStatus: true, modelHeader: AnyView(modelHeader))
            } else {
                ForEach(snapshot?.recent ?? []) { call in
                    HStack(alignment: .top, spacing: 6) {
                        callStatus(call)
                        LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], alignment: .leading, spacing: 4) {
                            ForEach(fields) { field in
                                Text("\(field.title) \(fieldValue(field, call))")
                                    .fixedSize(horizontal: false, vertical: true)
                                    .help(fieldValue(field, call))
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(.caption).monospacedDigit()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 3)
                }
            }
        }
    }

    private func callStatus(_ call: KeeperCall) -> some View {
        Image(systemName: call.failed ? "xmark.circle.fill" : "checkmark.circle.fill")
            .foregroundStyle(call.failed ? Color.red : Color.green)
            .help(call.failed ? "失败" : "成功")
            .accessibilityLabel(call.failed ? "失败" : "成功")
    }

    private func columnWidth(_ field: KeeperField, _ fields: [KeeperField]) -> CGFloat {
        func weight(_ field: KeeperField) -> CGFloat {
            switch field {
            case .model: return 1.6
            case .time: return 1.15
            case .apiName: return 1
            default: return 0.85
            }
        }
        // 380 pt popover minus outer and Keeper panel padding; reserve the status icon.
        let available: CGFloat = 338 - 14 - CGFloat(fields.count) * 5
        return available * weight(field) / fields.reduce(CGFloat(0)) { $0 + weight($1) }
    }

    private func tableValue(_ field: KeeperField, _ call: KeeperCall) -> String {
        if field == .time, let date = call.timestamp {
            let formatter = DateFormatter()
            formatter.dateFormat = "MM/dd HH:mm"
            return formatter.string(from: date)
        }
        return fieldValue(field, call)
    }

    private var customization: some View {
        VStack(alignment: .leading, spacing: 9) {
            Picker("日期范围", selection: $store.keeperPreferences.period) {
                ForEach(KeeperPeriod.allCases) { period in Text(period.title).tag(period) }
            }
            Text("布局与顺序").font(.caption.weight(.semibold))
            Picker("卡片列数", selection: Binding<Int>(get: {
                preferences.resolvedCardColumns
            }, set: { columns in
                store.keeperPreferences.cardColumns = columns
            })) {
                ForEach(1...3, id: \.self) { columns in
                    Text("\(columns) 列").tag(columns)
                }
            }
            Picker("区域顺序", selection: $store.keeperPreferences.recentFirst) {
                Text("统计在前").tag(false)
                Text("最近调用在前").tag(true)
            }
            Divider()
            Text("统计指标 · 勾选显示，箭头调整顺序").foregroundStyle(.secondary)
            ForEach(preferences.metricOrder) { metric in
                HStack(spacing: 4) {
                    Toggle(metric.title, isOn: Binding(get: {
                        store.keeperPreferences.metrics.contains(metric)
                    }, set: { enabled in
                        if enabled { store.keeperPreferences.metrics.append(metric) }
                        else { store.keeperPreferences.metrics.removeAll { $0 == metric } }
                    }))
                    Spacer()
                    reorderButtons(metric, order: $store.keeperPreferences.metricOrder)
                }
            }
            Divider()
            CallFieldsPicker(presets: [
                CallFieldPreset(title: "简洁", apply: { store.keeperPreferences.fields = [.model, .latency, .time] }),
                CallFieldPreset(title: "性能", apply: { store.keeperPreferences.fields = [.model, .latency, .ttft, .effort, .tier] }),
                CallFieldPreset(title: "Token 明细", apply: { store.keeperPreferences.fields = [.model, .inputTokens, .outputTokens, .cachedTokens, .reasoningTokens, .tokens] })
            ], count: preferences.fieldOrder.count, done: {}, showsDone: false) { fieldChoices }
            Divider()
            Picker("最近调用", selection: $store.keeperPreferences.recentCount) {
                Text("隐藏").tag(0)
                ForEach([3, 5, 10], id: \.self) { Text("\($0) 条").tag($0) }
            }
            Text("平均耗时和首字延迟仅统计成功且有有效计时的调用。设置立即生效并自动保存。")
                .font(.caption2).foregroundStyle(.secondary)
            HStack {
                Button("恢复默认") { store.keeperPreferences = KeeperPreferences() }
                Spacer()
                Button("完成") { customizing = false }
            }
        }
        .font(.caption)
        .toggleStyle(.checkbox)
        .padding(8)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
    }

    private var modelHeader: some View {
        CallModelFilterHeader(summary: preferences.selectedModels.map { $0.isEmpty ? "未选模型" : $0.joined(separator: "、") } ?? "全部模型",
                              filtered: preferences.selectedModels != nil, clear: { store.keeperPreferences.selectedModels = nil }, isPresented: $filteringModels) {
            modelFilter
        }
    }

    private var modelFilter: some View {
        let available = Array(Set((store.keeperSnapshot?.availableModels ?? []) + (preferences.selectedModels ?? []))).sorted()
        return CallModelPicker(models: available, multiple: true, allSelected: preferences.selectedModels == nil,
                               isSelected: { preferences.selectedModels?.contains($0) ?? true }, toggle: { model in
            var selection = preferences.selectedModels ?? available
            if selection.contains(model) { selection.removeAll { $0 == model } }
            else { selection.append(model) }
            store.keeperPreferences.selectedModels = selection.sorted()
        }, reset: { store.keeperPreferences.selectedModels = nil }, done: { filteringModels = false }, note: "同时筛选统计与最近调用。")
    }

    private var fieldChoices: some View {
        VStack(spacing: 0) {
            ForEach(preferences.fieldOrder) { field in
                CallFieldRow(title: field.title, selected: Binding(get: {
                    store.keeperPreferences.fields.contains(field)
                }, set: { enabled in
                    if enabled { store.keeperPreferences.fields.append(field) }
                    else { store.keeperPreferences.fields.removeAll { $0 == field } }
                }), canMoveUp: preferences.fieldOrder.first != field, canMoveDown: preferences.fieldOrder.last != field,
                             moveUp: { move(field, in: $store.keeperPreferences.fieldOrder, by: -1) },
                             moveDown: { move(field, in: $store.keeperPreferences.fieldOrder, by: 1) })
            }
        }
    }

    private func reorderButtons<T: Equatable>(_ item: T, order: Binding<[T]>) -> some View {
        HStack(spacing: 6) {
            Button { move(item, in: order, by: -1) } label: { Image(systemName: "arrow.up") }
                .disabled(order.wrappedValue.first == item).help("上移")
            Button { move(item, in: order, by: 1) } label: { Image(systemName: "arrow.down") }
                .disabled(order.wrappedValue.last == item).help("下移")
        }.buttonStyle(.borderless)
    }

    private func move<T: Equatable>(_ item: T, in order: Binding<[T]>, by offset: Int) {
        var items = order.wrappedValue
        guard let index = items.firstIndex(of: item), items.indices.contains(index + offset) else { return }
        items.swapAt(index, index + offset)
        order.wrappedValue = items
    }

    private func metricValue(_ metric: KeeperMetric, _ snapshot: KeeperSnapshot) -> String {
        switch metric {
        case .calls: return "\(snapshot.callCount)"
        case .success: return snapshot.successPercent.map { String(format: "%.1f%%", $0) } ?? "—"
        case .tokens: return formatTokenCount(snapshot.totalTokens)
        case .latency: return seconds(snapshot.averageLatencyMS)
        case .ttft: return seconds(snapshot.averageTTFTMS)
        }
    }
    private func fieldValue(_ field: KeeperField, _ call: KeeperCall) -> String {
        switch field {
        case .model: return call.model
        case .latency: return seconds(call.latencyMS)
        case .ttft: return seconds(call.ttftMS)
        case .tokens: return call.tokens.map(formatTokenCount) ?? "—"
        case .time: return call.timestamp.map { $0.formatted(.dateTime.month().day().hour().minute()) } ?? "—"
        case .inputTokens: return call.inputTokens.map(formatTokenCount) ?? "—"
        case .outputTokens: return call.outputTokens.map(formatTokenCount) ?? "—"
        case .cachedTokens: return call.cachedTokens.map(formatTokenCount) ?? "—"
        case .reasoningTokens: return call.reasoningTokens.map(formatTokenCount) ?? "—"
        case .effort: return call.effort ?? "—"
        case .tier: return call.tier ?? "—"
        case .apiName: return call.apiName
        }
    }
    private func seconds(_ milliseconds: Double?) -> String {
        milliseconds.map { String(format: "%.1fs", $0 / 1000) } ?? "—"
    }
}
