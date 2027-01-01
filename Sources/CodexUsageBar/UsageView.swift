import AppKit
import CodexUsageCore
import SwiftUI

struct UsagePopoverView: View {
    @EnvironmentObject private var store: UsageStore
    @AppStorage("callDataSource.v1") private var callSource = "keeper"
    @State private var activityExpanded = false
    @State private var contentHeight: CGFloat = 420
    @State private var heightLimit: CGFloat = 720
    var availableHeight: () -> CGFloat = { (NSScreen.main?.visibleFrame.height ?? 760) - 40 }
    var onHeightChange: (CGFloat) -> Void = { _ in }

    private var viewportHeight: CGFloat { min(contentHeight, heightLimit) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 9) {
                header

                OfficialCreditCard(store: store.apiStore.credits)

                if let snapshot = store.snapshot {
                    // Hide Spark and gpt-reserve quota cards; keep the underlying data intact.
                    ForEach(snapshot.rateLimits.orderedBuckets.filter { metered in
                        !metered.id.localizedCaseInsensitiveContains("spark") &&
                        !(metered.bucket.limitName ?? "").localizedCaseInsensitiveContains("spark") &&
                        !metered.id.localizedCaseInsensitiveContains("gpt-reserve") &&
                        !(metered.bucket.limitName ?? "").localizedCaseInsensitiveContains("gpt-reserve")
                    }) { metered in
                        RateLimitCard(metered: metered, fetchedAt: snapshot.fetchedAt)
                    }


                } else {
                    emptyState
                }

                if let errorMessage = store.errorMessage {
                    errorBanner(errorMessage)
                }

                keeperSection

                if let tokenUsage = store.snapshot?.tokenUsage {
                    DisclosureGroup("Codex Token 活动", isExpanded: $activityExpanded) {
                        TokenUsageSection(usage: tokenUsage, fetchedAt: store.snapshot?.tokenUsageFetchedAt)
                            .padding(.top, 6)
                    }
                    .font(.caption)
                }
                actions
            }
            .padding(12)
            .frame(width: 380)
            .fixedSize(horizontal: false, vertical: true)
            .background(GeometryReader { geometry in
                Color.clear.preference(key: PopoverContentHeight.self, value: geometry.size.height)
            })
        }
        .scrollDisabled(contentHeight <= viewportHeight)
        .frame(width: 380, height: viewportHeight, alignment: .top)
        // The hosting window and measured viewport resize in separate layout passes.
        // Fill the old bounds from the top instead of centering the new viewport.
        .frame(maxHeight: .infinity, alignment: .top)
        .onPreferenceChange(PopoverContentHeight.self) { height in
            guard height > 0 else { return }
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                contentHeight = ceil(height)
            }
        }
        .onChange(of: viewportHeight) { height in
            onHeightChange(height)
        }
        .onAppear {
            heightLimit = max(160, availableHeight())
            onHeightChange(viewportHeight)
            store.activate()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSPopover.willShowNotification)) { _ in
            heightLimit = max(160, availableHeight())
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(nsImage: CodexMenuBarIcon.image)
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(width: 21, height: 21)
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(connectionColor.gradient, in: RoundedRectangle(cornerRadius: 8))
                .help(store.connectionLabel)
                .accessibilityLabel("Codex：\(store.connectionLabel)")

            Text("Codex 用量")
                .font(.headline)

            Spacer()

            if let credits = store.snapshot?.rateLimits.primaryCodexBucket?.bucket.credits,
               credits.unlimited || (credits.hasCredits && credits.balance != nil) {
                Label(credits.unlimited ? "credits ∞" : "credits \(formatCreditBalance(credits.balance))",
                      systemImage: "creditcard")
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .layoutPriority(1)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .frame(height: 24)
                    .background(.quaternary.opacity(0.55), in: Capsule())
                    .help("额外 credits：\(credits.unlimited ? "不限量" : formatCreditBalance(credits.balance))")
            }

            if let resetCredits = store.snapshot?.rateLimits.rateLimitResetCredits,
               resetCredits.availableCount > 0 {
                Label("可重置 \(resetCredits.availableCount) 次", systemImage: "arrow.counterclockwise")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.blue)
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .background(.blue.opacity(0.10), in: Capsule())
                    .help("当前可用的 Codex 额度重置次数")
            }

        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            if store.isRefreshing {
                ProgressView()
                Text("正在读取 Codex 用量…")
            } else {
                Image(systemName: "exclamationmark.circle")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                Text("暂时无法读取 Codex 用量")
            }
            Text(store.isRefreshing ? "使用现有 Codex 登录，无需 API Key" : "请查看下方错误信息，或在高级设置中检查连接")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, minHeight: 110)
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(message)
                .font(.caption)
                .textSelection(.enabled)
            Spacer(minLength: 0)
            Button("检查连接…") { store.showAdvancedSettings() }
                .buttonStyle(.borderless).font(.caption)
        }
        .padding(10)
        .background(.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 9))
    }

    private var keeperSection: some View {
        Group {
            if callSource == "openai" { OfficialAPIPanel(store: store.apiStore, showCreditCard: false) }
            else { KeeperPanel() }
        }.onChange(of: callSource) { _ in store.refreshVisiblePanel() }
    }

    private var actions: some View {
        HStack {
            Button {
                store.refresh(forceAPI: true)
            } label: {
                Label("刷新", systemImage: "arrow.clockwise")
            }
            .buttonStyle(.borderedProminent)
            .disabled(store.isRefreshing || store.isKeeperRefreshing)


            Text(callSource == "openai" ? "用量每 5 分钟刷新" : "每 2 分钟自动刷新")
                .font(.caption2)
                .foregroundStyle(.secondary)

            Spacer()

            if store.isRefreshing || store.isKeeperRefreshing {
                ProgressView()
                    .controlSize(.small)
                    .help("正在刷新")
            }

            Button { store.showAdvancedSettings() } label: { Image(systemName: "gearshape") }
                .buttonStyle(.borderless).help("设置 → 高级").accessibilityLabel("设置")

            Button("退出") {
                store.quit()
            }
            .buttonStyle(.bordered)
        }
    }

    private var connectionColor: Color {
        switch store.connectionState {
        case .connected: return .green
        case .connecting, .reconnecting: return .orange
        case .stopped: return .secondary
        }
    }
}

private struct RateLimitCard: View {
    @EnvironmentObject private var store: UsageStore
    let metered: MeteredRateLimit
    let fetchedAt: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                HStack(spacing: 6) {
                    Text(displayName)
                        .font(.subheadline.weight(.semibold))
                    if let plan = metered.bucket.planType {
                        Text(planDisplayName(plan))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if metered.bucket.rateLimitReachedType != nil {
                    HStack(spacing: 3) {
                        Image(systemName: "exclamationmark.octagon.fill")
                        Text("已达上限")
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.red)
                }
                if let primary = metered.bucket.primary, primary.resetDate != nil {
                    ResetTimeProgressBar(window: primary)
                }
            }

            if let primary = metered.bucket.primary {
                RateLimitWindowRow(window: primary, fetchedAt: fetchedAt, showsResetDate: false)
                QuotaHistoryCurve(window: primary, series: store.quotaHistory.current(bucketID: metered.id, slot: "primary", window: primary))
            }
            if let secondary = metered.bucket.secondary {
                RateLimitWindowRow(window: secondary, fetchedAt: fetchedAt)
                QuotaHistoryCurve(window: secondary, series: store.quotaHistory.current(bucketID: metered.id, slot: "secondary", window: secondary))
            }

            creditNote
        }
        .padding(9)
        .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    @ViewBuilder
    private var creditNote: some View {
        if let individual = metered.bucket.individualLimit {
            Text("个人限额剩余 \(individual.remainingPercent)%")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var displayName: String {
        if metered.id == "codex" { return "Codex" }
        return metered.bucket.limitName ?? metered.id
    }
}

/// Time progress is independent of how much quota has been consumed.
private struct ResetTimeProgressBar: View {
    let window: RateLimitWindow

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            if let resetDate = window.resetDate {
                let duration = Double(window.windowDurationMins ?? 0) * 60
                let elapsed = duration > 0
                    ? min(1, max(0, 1 - resetDate.timeIntervalSince(context.date) / duration))
                    : 0
                let description = resetDescription(resetDate)
                let percentage = String(format: "%.1f%%", elapsed * 100)
                let resetTime: String = {
                    let formatter = DateFormatter()
                    formatter.locale = Locale(identifier: "zh_CN")
                    formatter.dateFormat = "M/d HH:mm"
                    return formatter.string(from: resetDate)
                }()
                let progressLabel = duration > 0
                    ? "\(resetTime)重置 · \(percentage)"
                    : "\(resetTime)重置"
                ZStack {
                    GeometryReader { geometry in
                        ZStack(alignment: .leading) {
                            RoundedRectangle(cornerRadius: 5)
                                .fill(Color.primary.opacity(0.07))
                            Rectangle()
                                .fill(Color.blue.opacity(0.25))
                                .frame(width: geometry.size.width * elapsed)
                        }
                    }
                    Label(progressLabel, systemImage: "clock")
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .padding(.horizontal, 6)
                }
                .frame(width: 170, height: 18)
                .clipShape(RoundedRectangle(cornerRadius: 5))
                .help(duration > 0
                      ? "当前额度周期已过去 \(percentage)；\(description)"
                      : "\(description)；未提供周期长度")
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("额度重置时间")
                .accessibilityValue(duration > 0
                                    ? "周期已过去 \(percentage)；\(description)"
                                    : description)
            }
        }
    }
}

private struct RateLimitWindowRow: View {
    let window: RateLimitWindow
    let fetchedAt: Date
    var showsResetDate = true

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            FocusIndependentProgressBar(
                value: Double(window.remainingPercent) / 100,
                color: progressColor,
                title: windowTitle(window.windowDurationMins),
                remainingPercent: window.remainingPercent,
                fetchedAt: fetchedAt
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(windowTitle(window.windowDurationMins))
            .accessibilityValue("剩余 \(window.remainingPercent)%")

            if showsResetDate, let resetDate = window.resetDate {
                HStack(spacing: 4) {
                    Image(systemName: "clock")
                    Text(resetDescription(resetDate))
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
        }
    }

    private var progressColor: Color {
        switch window.remainingPercent {
        case 0..<20: return .red
        case 20..<45: return .orange
        default: return .green
        }
    }
}

/// A display-only progress bar that keeps its semantic color even when this
/// menu-bar popover intentionally leaves keyboard focus in another app.
private struct FocusIndependentProgressBar: View {
    let value: Double
    let color: Color
    let title: String
    let remainingPercent: Int
    let fetchedAt: Date

    private var clampedValue: Double {
        min(max(value, 0), 1)
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.primary.opacity(0.07))
                Rectangle()
                    .fill(color.opacity(0.25))
                    .frame(width: geometry.size.width * clampedValue)
                HStack {
                    Text(title)
                    Spacer()
                    Text("更新 \(fetchedAt.formatted(date: .omitted, time: .standard))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    Text("剩余 \(remainingPercent)%")
                        .monospacedDigit()
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.primary)
                .padding(.horizontal, 10)
            }
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .frame(height: 30)
    }
}

private struct TokenUsageSection: View {
    let usage: TokenUsageResponse
    let fetchedAt: Date?

    private var sortedBuckets: [DailyUsageBucket] {
        (usage.dailyUsageBuckets ?? []).sorted { $0.startDate < $1.startDate }
    }

    private var latestBucket: DailyUsageBucket? {
        sortedBuckets.last
    }

    private var lastSevenTokens: Int64? {
        guard !sortedBuckets.isEmpty else { return nil }
        return sortedBuckets.suffix(7).reduce(0) { $0 + $1.tokens }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Label("Token 活动", systemImage: "chart.bar.fill")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                VStack(alignment: .trailing, spacing: 1) {
                    if let streak = usage.summary.currentStreakDays {
                        Text("连续 \(streak) 天")
                    }
                    if let fetchedAt {
                        Text("更新于 \(fetchedAt.formatted(date: .omitted, time: .shortened))")
                    }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }

            HStack(spacing: 8) {
                MetricTile(
                    title: latestBucket.map { "最近日 · \(shortDate($0.startDate))" } ?? "最近日",
                    value: latestBucket.map { formatTokenCount($0.tokens) } ?? "—"
                )
                MetricTile(
                    title: "最近 7 个活跃日",
                    value: lastSevenTokens.map(formatTokenCount) ?? "—"
                )
                MetricTile(
                    title: "累计",
                    value: usage.summary.lifetimeTokens.map(formatTokenCount) ?? "—"
                )
            }
        }
    }
}

struct MetricTile: View {
    let title: String
    let value: String
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 2 : 4) {
            Text(value)
                .font(.system(compact ? .caption : .callout, design: .rounded, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, compact ? 7 : 9)
        .padding(.vertical, compact ? 5 : 9)
        .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: compact ? 7 : 9))
    }
}

private func planDisplayName(_ value: String) -> String {
    switch value {
    case "free": return "Free"
    case "go": return "Go"
    case "plus": return "Plus"
    case "pro": return "Pro"
    case "prolite": return "Pro Lite"
    case "team": return "Team"
    case "business", "self_serve_business_usage_based": return "Business"
    case "enterprise", "enterprise_cbp_usage_based": return "Enterprise"
    case "edu": return "Edu"
    default: return value
    }
}

private func windowTitle(_ minutes: Int64?) -> String {
    guard let minutes else { return "额度窗口" }
    if minutes % 10_080 == 0 {
        let weeks = minutes / 10_080
        return weeks == 1 ? "7 天额度" : "\(weeks) 周额度"
    }
    if minutes % 1_440 == 0 {
        return "\(minutes / 1_440) 天额度"
    }
    if minutes % 60 == 0 {
        return "\(minutes / 60) 小时额度"
    }
    return "\(minutes) 分钟额度"
}

private func resetDescription(_ date: Date) -> String {
    if date <= Date() {
        return "重置时间已到，等待服务更新"
    }
    let relative = RelativeDateTimeFormatter()
    relative.locale = Locale(identifier: "zh_CN")
    relative.unitsStyle = .full
    let relativeText = relative.localizedString(for: date, relativeTo: Date())

    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "zh_CN")
    formatter.dateFormat = Calendar.current.isDateInToday(date) ? "HH:mm" : "M月d日 HH:mm"
    return "\(relativeText)重置（\(formatter.string(from: date))）"
}

private func formatCreditBalance(_ balance: String?) -> String {
    guard let balance, let value = Decimal(string: balance, locale: Locale(identifier: "en_US_POSIX")) else {
        return "—"
    }
    let formatter = NumberFormatter()
    formatter.locale = Locale(identifier: "zh_CN")
    formatter.numberStyle = .decimal
    formatter.minimumFractionDigits = 0
    formatter.maximumFractionDigits = 0
    formatter.roundingMode = .floor
    formatter.usesGroupingSeparator = false
    return formatter.string(from: NSDecimalNumber(decimal: value)) ?? "—"
}

func formatTokenCount(_ value: Int64) -> String {
    let number = Double(value)
    if abs(value) >= 100_000_000 {
        return String(format: "%.1f 亿", number / 100_000_000)
    }
    if abs(value) >= 10_000 {
        return String(format: "%.1f 万", number / 10_000)
    }
    return NumberFormatter.localizedString(from: NSNumber(value: value), number: .decimal)
}

private func shortDate(_ isoDate: String) -> String {
    let parts = isoDate.split(separator: "-")
    guard parts.count == 3 else { return isoDate }
    return "\(parts[1])/\(parts[2])"
}

private struct PopoverContentHeight: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}
