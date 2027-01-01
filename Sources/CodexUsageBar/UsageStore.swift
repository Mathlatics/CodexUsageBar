import AppKit
import CodexUsageCore
import Foundation
import SwiftUI

@MainActor
final class UsageStore: ObservableObject {
    private var advancedSettingsWindow: NSWindow?
    let apiStore = OfficialAPIStore()
    func refreshVisiblePanel() {
        if UserDefaults.standard.string(forKey: "callDataSource.v1") == "openai" { apiStore.refresh() }
        else { refreshKeeper() }
    }
    @Published private(set) var quotaHistory = QuotaHistory()
    @Published private(set) var quotaHistoryError: String?
    private static var historyURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("CodexUsageBar/quota-history.json")
    }
    @Published private(set) var snapshot: UsageSnapshot?
    @Published private(set) var connectionState: CodexConnectionState = .stopped
    @Published private(set) var isRefreshing = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var codexExecutablePath = ""

    @Published private(set) var keeperSnapshot: KeeperSnapshot?
    @Published private(set) var keeperError: String?
    @Published private(set) var isKeeperRefreshing = false

    @Published var keeperPreferences = KeeperPreferences.load() {
        didSet {
            keeperPreferences.save()
            if oldValue.period != keeperPreferences.period || oldValue.recentCount != keeperPreferences.recentCount || oldValue.selectedModels != keeperPreferences.selectedModels {
                refreshKeeper()
            }
        }
    }

    func refreshKeeper() {
        guard !isKeeperRefreshing else { return }
        isKeeperRefreshing = true
        let preferences = keeperPreferences
        Task {
            let result = await Task.detached(priority: .utility) {
                Result { try KeeperReader.read(period: preferences.period, recentLimit: preferences.recentCount, selectedModels: preferences.selectedModels) }
            }.value
            guard preferences.period == keeperPreferences.period,
                  preferences.recentCount == keeperPreferences.recentCount,
                  preferences.selectedModels == keeperPreferences.selectedModels else {
                isKeeperRefreshing = false
                refreshKeeper()
                return
            }
            switch result {
            case .success(let snapshot):
                keeperSnapshot = snapshot
                keeperError = nil
            case .failure(let error):
                keeperError = error.localizedDescription
            }
            isKeeperRefreshing = false
        }
    }

    private static let preferredPathKey = "preferredCodexExecutablePath"
    private let refreshInterval: TimeInterval = 120
    private var client: CodexAppServerClient?
    private var timer: Timer?
    private var isActivated = false

    init() {
        if FileManager.default.fileExists(atPath: Self.historyURL.path) {
            do {
                quotaHistory = try JSONDecoder().decode(QuotaHistory.self, from: Data(contentsOf: Self.historyURL))
            } catch {
                quotaHistoryError = "历史记录读取失败；本次记录暂不覆盖原文件"
            }
        }
        // A menu-bar scene may not create its popover until the first click. Start
        // the data source here so the title is already useful before that click.
        activate()
    }

    var menuBarText: String {
        if let window = snapshot?.rateLimits.primaryCodexBucket?.bucket.primary {
            let staleMarker = errorMessage == nil ? "" : " !"
            return "\(window.remainingPercent)%\(staleMarker)"
        }
        if errorMessage != nil {
            return "!"
        }
        return "…"
    }

    var connectionLabel: String {
        switch connectionState {
        case .stopped: return "未连接"
        case .connecting: return "连接中"
        case .connected: return "已连接"
        case .reconnecting: return "重连中"
        }
    }

    func activate() {
        guard !isActivated else { return }
        isActivated = true
        configureClient()
        refresh()

        let timer = Timer(timeInterval: refreshInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refresh()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func refresh(forceAPI: Bool = false) {
        refreshKeeper()
        apiStore.refresh(force: forceAPI)
        if client == nil {
            configureClient()
        }
        guard let client else {
            isRefreshing = false
            return
        }
        isRefreshing = true
        client.refresh()
    }

    func showAdvancedSettings() {
        if advancedSettingsWindow == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 490, height: 350), styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.title = "Codex 用量设置 · 高级"
            window.isReleasedWhenClosed = false
            window.contentViewController = NSHostingController(rootView: AdvancedConnectionSettingsView(store: self))
            window.center()
            advancedSettingsWindow = window
        }
        advancedSettingsWindow?.makeKeyAndOrderFront(nil)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    func chooseCodexExecutable() {
        let panel = NSOpenPanel()
        panel.title = "选择 codex 可执行文件"
        panel.message = "请选择 Codex CLI 的 codex 文件。应用只会启动官方 App Server，不会读取登录凭据文件。"
        panel.prompt = "选择"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true

        if panel.runModal() == .OK, let url = panel.url {
            UserDefaults.standard.set(url.path, forKey: Self.preferredPathKey)
            restartClient()
        }
    }

    func useAutomaticallyDetectedExecutable() {
        UserDefaults.standard.removeObject(forKey: Self.preferredPathKey)
        restartClient()
    }

    func quit() {
        timer?.invalidate()
        client?.stop()
        NSApplication.shared.terminate(nil)
    }

    private func restartClient() {
        if let client {
            client.onSnapshot = nil
            client.onError = nil
            client.onConnectionStateChange = nil
            client.stop()
        }
        client = nil
        snapshot = nil
        connectionState = .stopped
        errorMessage = nil
        configureClient()
        refresh()
    }

    private func recordQuotaHistory(_ snapshot: UsageSnapshot) {
        let previous = quotaHistory
        for metered in snapshot.rateLimits.orderedBuckets {
            if let primary = metered.bucket.primary {
                quotaHistory.record(bucketID: metered.id, slot: "primary", window: primary, at: snapshot.fetchedAt)
            }
            if let secondary = metered.bucket.secondary {
                quotaHistory.record(bucketID: metered.id, slot: "secondary", window: secondary, at: snapshot.fetchedAt)
            }
        }
        guard quotaHistory != previous, quotaHistoryError == nil else { return }
        do {
            try FileManager.default.createDirectory(at: Self.historyURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(quotaHistory).write(to: Self.historyURL, options: .atomic)
        } catch {
            quotaHistoryError = "历史记录未能保存，当前曲线仍可查看"
        }
    }

    private func configureClient() {
        let preferredPath = UserDefaults.standard.string(forKey: Self.preferredPathKey)
        guard let executableURL = CodexExecutableLocator.locate(preferredPath: preferredPath) else {
            codexExecutablePath = "未找到"
            errorMessage = CodexClientError.executableNotFound.localizedDescription
            return
        }

        codexExecutablePath = executableURL.path
        let client = CodexAppServerClient(executableURL: executableURL)
        client.onSnapshot = { [weak self, weak client] snapshot in
            guard let self, let client, self.client === client else { return }
            self.recordQuotaHistory(snapshot)
            self.snapshot = snapshot
            self.isRefreshing = false
            self.errorMessage = nil
        }
        client.onError = { [weak self, weak client] error in
            guard let self, let client, self.client === client else { return }
            self.isRefreshing = false
            self.errorMessage = error.localizedDescription
        }
        client.onConnectionStateChange = { [weak self, weak client] state in
            guard let self, let client, self.client === client else { return }
            self.connectionState = state
        }
        self.client = client
        client.start()
    }
}
