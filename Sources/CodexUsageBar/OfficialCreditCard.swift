import CodexUsageCore
import SwiftUI

struct OfficialCreditCard: View {
    @ObservedObject var store: OfficialCreditsStore
    @State private var showingDetails = false
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("API 额度").font(.subheadline.weight(.semibold))
                Spacer()
                if let next = store.nextRefill {
                    Label("回满 " + next.formatted(.dateTime.month(.twoDigits).day(.twoDigits).hour().minute()), systemImage: "clock.arrow.circlepath")
                        .font(.caption2).monospacedDigit()
                } else if let value = store.snapshot {
                    Label(value.nextExpiry.map { "\(value.expiryCount > 1 ? "最早到期" : "到期") \($0)" } ?? (value.grants.contains(where: { $0.available && $0.remainingUSD > 0 }) ? "无到期日" : "无可用额度"), systemImage: "clock")
                        .font(.caption2).monospacedDigit()
                        .padding(.horizontal, 6).frame(height: 18)
                        .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 5))
                }
                Button { showingDetails = true } label: {
                    Image(systemName: store.cacheError != nil || store.estimateError != nil || store.nextRefill == nil && store.snapshot?.expiryNeedsRefresh() == true ? "exclamationmark.circle" : "ellipsis.circle")
                        .foregroundStyle(store.cacheError != nil || store.estimateError != nil || store.nextRefill == nil && store.snapshot?.expiryNeedsRefresh() == true ? Color.orange : Color.secondary)
                }
                .buttonStyle(.borderless)
                .help("额度详情与同步")
                .accessibilityLabel("API 额度详情与同步")
                .popover(isPresented: $showingDetails) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("API 额度详情").font(.headline)
                        OfficialCreditSettings(store: store)
                        if store.nextRefill == nil && store.snapshot?.expiryNeedsRefresh() == true {
                            Text("已到标注的到期日，请重新核对余额。")
                                .font(.caption).foregroundStyle(.orange)
                        }
                        if let error = store.cacheError { Text(error).font(.caption).foregroundStyle(.orange) }
                    }.padding(14).frame(width: 330)
                }
            }
            if let value = store.snapshot {
                balanceBar(value)
                    .help("\(value.organization) · 估算起点 \(value.checkedAt.formatted(date: .numeric, time: .shortened)) · 非实时。按最近一次回满或官方同步后的用量估算。")
            } else {
                Button("同步官方额度…") { store.openBrowserSync() }
                    .buttonStyle(.borderless).font(.caption)
            }
        }.padding(9)
        .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
    private func balanceBar(_ value: OfficialCreditSnapshot) -> some View {
        let estimate = store.activeEstimate
        let remaining = estimate?.remainingUSD ?? value.remainingUSD
        let fractionRemaining = value.totalUSD > 0 ? min(1, max(0, NSDecimalNumber(decimal: remaining / value.totalUSD).doubleValue)) : 0
        let color: Color = store.nextRefill == nil && value.expiryNeedsRefresh() ? .orange : (fractionRemaining < 0.2 ? .red : fractionRemaining < 0.45 ? .orange : .green)
        return GeometryReader { geometry in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.07))
                Rectangle().fill(color.opacity(0.25))
                    .frame(width: geometry.size.width * fractionRemaining)
                HStack {
                    Text("\(estimate == nil ? (value.origin == .monthlyRefill ? "回满额度" : "上次剩余") : "估算剩余") \(estimate?.isComplete == false ? "≤ " : "")\(apiCostMoney(remaining))")
                    Spacer()
                    Text("总额 \(apiCostMoney(value.totalUSD))").font(.caption2).foregroundStyle(.secondary)
                }.font(.caption.weight(.semibold)).monospacedDigit()
                    .foregroundStyle(.primary).padding(.horizontal, 10)
            }.clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }.frame(height: 30)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("API 额度")
        .accessibilityValue("\(estimate == nil ? (value.origin == .monthlyRefill ? "回满额度" : "上次剩余") : "估算剩余") \(estimate?.isComplete == false ? "≤ " : "")\(apiCostMoney(remaining))，总额 \(apiCostMoney(value.totalUSD))")
    }
}

struct OfficialCreditSettings: View {
    @ObservedObject var store: OfficialCreditsStore
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("每月自动回满", isOn: $store.refill.enabled)
            if store.refill.enabled {
                HStack(spacing: 5) {
                    Picker("每月", selection: $store.refill.day) {
                        ForEach(1...31, id: \.self) { Text("\($0) 日").tag($0) }
                    }.fixedSize()
                    DatePicker("时间", selection: Binding(get: {
                        let minutes = store.refill.minutes
                        return Calendar.current.date(from: DateComponents(hour: minutes / 60, minute: minutes % 60)) ?? Date()
                    }, set: { date in
                        let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
                        store.refill.minutes = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
                    }), displayedComponents: .hourAndMinute).fixedSize()
                }
                Text("按本机时间回满至上次同步的可用总额，之后扣除估算费用。月份天数不足时取月末。新的官方同步优先。")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            Divider()
            if let value = store.official {
                Text("账单组织：\(value.organization) · 上次核对 \(value.checkedAt.formatted(date: .numeric, time: .shortened))")
                    .font(.caption2).foregroundStyle(.secondary)
                Text("上次同步记录 · 非实时余额").font(.caption2).foregroundStyle(.secondary)
                Text("总额 \(apiMoney(value.totalUSD)) · 剩余 \(apiMoney(value.remainingUSD)) · \(value.nextExpiry.map { "到期 " + $0 } ?? "无可用批次的到期日")")
                    .font(.caption)
                DisclosureGroup("全部额度批次") {
                    ForEach(Array(value.grants.enumerated()), id: \.offset) { _, grant in
                        Text("\(grant.received) · \(grant.state) · \(apiMoney(grant.remainingUSD)) / \(apiMoney(grant.totalUSD)) · \(grant.expires.map { "到期 " + $0 } ?? "无到期日")")
                            .font(.caption2).textSelection(.enabled)
                    }
                }.font(.caption)
            }
            if let estimate = store.activeEstimate {
                Text("估算剩余 \(apiCostMoney(estimate.remainingUSD)) · 本段估算支出 \(apiCostMoney(estimate.spentUSD))")
                    .font(.caption)
                Text("估算更新 \(estimate.fetchedAt.formatted(date: .numeric, time: .shortened))。按整个组织的用量计算，与下方筛选无关；请确保 Admin Key 和网页额度属于同一组织。同步当分钟的不足一分钟用量不计入；官方用量可能延迟。未计入工具、缓存写入、长上下文及档位差价或折扣。")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            if let error = store.estimateError { Text(error).font(.caption).foregroundStyle(.orange) }
            Link("查看官方账单 ↗", destination: URL(string: "https://platform.openai.com/settings/organization/billing/credit-grants")!)
            Button("在 Chromium 中同步…") { store.openBrowserSync() }
            Text("使用 Chromium 扩展复用浏览器登录，App 无需单独登录。可在扩展中手动同步或开启每 30 分钟更新；浏览器关闭、会话失效时保留上次记录。Admin Key 的用量／费用查询独立运行。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
