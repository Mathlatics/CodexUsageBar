import CodexUsageCore
import AppKit
import Foundation
import SwiftUI

/// Reads local records supplied by the browser extension. No web login or network polling.
@MainActor final class OfficialCreditsStore: ObservableObject {
    @Published private(set) var snapshot: OfficialCreditSnapshot?
    @Published private(set) var cacheError: String?
    @Published private(set) var estimate: OfficialCreditEstimate?
    @Published private(set) var estimateError: String?
    var onSnapshotChange: (() -> Void)?
    private static var estimateURL: URL { cacheURL.deletingLastPathComponent().appendingPathComponent("official-credit-estimate.json") }
    var activeEstimate: OfficialCreditEstimate? {
        guard let estimate, estimate.baseline == snapshot else { return nil }
        return estimate
    }
    func apply(_ value: OfficialCreditEstimate) {
        guard value.baseline == snapshot else { return }
        estimate = value
        estimateError = value.isComplete ? nil : "部分估算，余额为上限；未计价模型：" + value.unpricedModels.joined(separator: "、")
        do {
            let bytes = try JSONEncoder().encode(value)
            let previousMask = umask(0o077)
            defer { umask(previousMask) }
            try bytes.write(to: Self.estimateURL, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: Self.estimateURL.path)
        } catch { estimateError = "余额估算已更新，但本地保存失败。" }
    }
    func estimateFailed(_ message: String) { estimateError = "余额估算未更新：" + message }
    func clearEstimate() {
        estimate = nil; estimateError = nil
        try? FileManager.default.removeItem(at: Self.estimateURL)
    }
    private static let refillKey = "officialCredits.monthlyRefill.v1"
    @Published var refill = UserDefaults.standard.data(forKey: refillKey)
        .flatMap { try? JSONDecoder().decode(MonthlyRefill.self, from: $0) } ?? MonthlyRefill() {
        didSet {
            UserDefaults.standard.set(try? JSONEncoder().encode(refill), forKey: Self.refillKey)
            reload()
        }
    }
    @Published private(set) var official: OfficialCreditSnapshot?
    @Published private(set) var nextRefill: Date?
    private var timer: Timer?
    private var wakeObserver: NSObjectProtocol?
    private var zoneObserver: NSObjectProtocol?
    private var observer: NSObjectProtocol?
    static var cacheURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("CodexUsageBar/official-credits.json")
    }
    init() {
        // Explicitly retire the old opt-in. A future implementation must not silently resume it.
        UserDefaults.standard.set(false, forKey: "officialCredits.autoSync.v1")
        reload()
        if let data = try? Data(contentsOf: Self.estimateURL),
           let value = try? JSONDecoder().decode(OfficialCreditEstimate.self, from: data),
           value.baseline == snapshot, value.spentUSD >= 0 {
            estimate = value
            estimateError = value.isComplete ? nil : "部分估算，余额为上限；未计价模型：" + value.unpricedModels.joined(separator: "、")
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.reload() }
        }
        zoneObserver = NotificationCenter.default.addObserver(forName: .NSSystemTimeZoneDidChange, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.reload() }
        }
        observer = DistributedNotificationCenter.default().addObserver(forName: Notification.Name(BrowserCreditBridge.notification), object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.reload() }
        }
    }
    deinit {
        timer?.invalidate()
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        if let zoneObserver { NotificationCenter.default.removeObserver(zoneObserver) }
        if let observer { DistributedNotificationCenter.default().removeObserver(observer) }
    }
    func reload() {
        if let data = try? Data(contentsOf: Self.cacheURL) {
            do {
                let value = try JSONDecoder().decode(OfficialCreditSnapshot.self, from: data)
                guard !value.organization.isEmpty, !value.grants.isEmpty,
                      value.grants.allSatisfy({ $0.totalUSD >= 0 && $0.remainingUSD >= 0 && $0.remainingUSD <= $0.totalUSD }) else { throw APIUsageError.message("额度记录格式无效") }
                if official != value { official = value }
                cacheError = nil
            } catch { cacheError = "无法读取上次核对的额度记录。" }
        }
        let now = Date()
        timer?.invalidate()
        nextRefill = refill.enabled ? refill.cycle(at: now).next : nil
        if let nextRefill {
            let alarm = Timer(fire: nextRefill, interval: 0, repeats: false) { [weak self] _ in
                Task { @MainActor in self?.reload() }
            }
            timer = alarm
            RunLoop.main.add(alarm, forMode: .common)
        }
        guard let official else { return }
        let baseline = refill.baseline(for: official, at: now)
        if snapshot != baseline {
            if snapshot != nil { clearEstimate() }
            snapshot = baseline
            onSnapshotChange?()
        }
    }
    func openBrowserSync() {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "io.ungoogled-software.ungoogled-chromium"),
              let url = URL(string: BrowserCreditBridge.origin + "popup.html") else {
            cacheError = "请先安装 Chromium 及配套的额度扩展。"; return
        }
        NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration()) { [weak self] _, error in
            if error != nil { Task { @MainActor in self?.cacheError = "无法打开 Chromium，请手动点击浏览器中的额度扩展。" } }
        }
    }
}
