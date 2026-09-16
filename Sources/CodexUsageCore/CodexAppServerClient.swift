import Foundation

public enum CodexConnectionState: Equatable {
    case stopped
    case connecting
    case connected
    case reconnecting
}

public enum CodexClientError: LocalizedError {
    case executableNotFound
    case launchFailed(String)
    case disconnected
    case timeout
    case protocolError(String)
    case requestFailed(String)

    public var errorDescription: String? {
        switch self {
        case .executableNotFound:
            return "未找到 Codex 命令。请先安装 Codex CLI，或在连接设置中选择 codex 可执行文件。"
        case .launchFailed(let message):
            return "无法启动 Codex App Server：\(message)"
        case .disconnected:
            return "Codex App Server 已断开，正在等待自动重连。"
        case .timeout:
            return "读取 Codex 用量超时，请检查网络或重新登录 Codex。"
        case .protocolError(let message):
            return "Codex 协议响应无法解析：\(message)"
        case .requestFailed(let message):
            return "Codex 返回错误：\(message)"
        }
    }
}

public final class CodexAppServerClient {
    public var onSnapshot: ((UsageSnapshot) -> Void)?
    public var onError: ((Error) -> Void)?
    public var onConnectionStateChange: ((CodexConnectionState) -> Void)?

    private enum RequestKind {
        case initialize
        case rateLimits
        case tokenUsage
    }

    private let executableURL: URL
    private let queue = DispatchQueue(label: "com.leocyan.CodexUsageBar.app-server")
    private let initializeTimeout: TimeInterval
    private let rateLimitTimeout: TimeInterval
    private let tokenUsageTimeout: TimeInterval

    private var process: Process?
    private var stdinHandle: FileHandle?
    private var stdoutPipe: Pipe?
    private var receiveBuffer = Data()
    private var pendingRequests: [Int: RequestKind] = [:]
    private var currentRefreshRequestIDs = Set<Int>()
    private var nextRequestID = 1
    private var isInitialized = false
    private var refreshInFlight = false
    private var refreshRequested = false
    private var refreshGeneration = 0
    private var shouldRun = false
    private var intentionalStop = false
    private var reconnectAttempt = 0
    private var reconnectWorkItem: DispatchWorkItem?
    private var transportWriteFailed = false
    private var hasReportedTerminationError = false
    private var latestRateLimits: RateLimitsResponse?
    private var latestRateLimitsFetchedAt: Date?
    private var latestTokenUsage: TokenUsageResponse?
    private var latestTokenUsageFetchedAt: Date?
    private var didReceiveRateLimitsThisRefresh = false
    private var rateLimitRefreshWarning: Error?
    private var tokenUsageRefreshWarning: Error?
    private var serverUserAgent: String?

    public init(
        executableURL: URL,
        initializeTimeout: TimeInterval = 15,
        rateLimitTimeout: TimeInterval = 35,
        tokenUsageTimeout: TimeInterval = 45
    ) {
        self.executableURL = executableURL
        self.initializeTimeout = initializeTimeout
        self.rateLimitTimeout = rateLimitTimeout
        self.tokenUsageTimeout = tokenUsageTimeout
    }

    public func start() {
        queue.async { [weak self] in
            guard let self else { return }
            self.shouldRun = true
            self.refreshRequested = true
            self.startLocked(isReconnect: false)
        }
    }

    public func refresh() {
        queue.async { [weak self] in
            guard let self else { return }
            self.shouldRun = true
            self.refreshRequested = true
            if self.process?.isRunning != true {
                if self.reconnectWorkItem == nil {
                    self.startLocked(isReconnect: false)
                }
            } else if self.isInitialized {
                self.requestRefreshLocked()
            }
        }
    }

    public func stop() {
        queue.sync {
            stopLocked()
        }
    }

    private func startLocked(isReconnect: Bool) {
        reconnectWorkItem?.cancel()
        reconnectWorkItem = nil
        guard process?.isRunning != true else {
            if isInitialized, refreshRequested { requestRefreshLocked() }
            return
        }

        intentionalStop = false
        isInitialized = false
        refreshInFlight = false
        currentRefreshRequestIDs.removeAll()
        pendingRequests.removeAll()
        receiveBuffer.removeAll(keepingCapacity: true)
        transportWriteFailed = false
        hasReportedTerminationError = false
        emitConnectionState(isReconnect ? .reconnecting : .connecting)

        let process = Process()
        let inputPipe = Pipe()
        let outputPipe = Pipe()
        process.executableURL = executableURL
        process.arguments = ["app-server", "--stdio"]
        process.standardInput = inputPipe
        process.standardOutput = outputPipe
        process.standardError = FileHandle.nullDevice

        outputPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            self?.queue.async { [weak self] in
                self?.receiveLocked(data)
            }
        }

        process.terminationHandler = { [weak self] endedProcess in
            self?.queue.async { [weak self] in
                self?.processDidTerminateLocked(endedProcess)
            }
        }

        do {
            try process.run()
            self.process = process
            self.stdinHandle = inputPipe.fileHandleForWriting
            self.stdoutPipe = outputPipe
            sendInitializeLocked()
        } catch {
            outputPipe.fileHandleForReading.readabilityHandler = nil
            self.process = nil
            self.stdinHandle = nil
            self.stdoutPipe = nil
            emitError(CodexClientError.launchFailed(error.localizedDescription))
            scheduleReconnectLocked()
        }
    }

    private func stopLocked() {
        shouldRun = false
        intentionalStop = true
        reconnectWorkItem?.cancel()
        reconnectWorkItem = nil
        stdoutPipe?.fileHandleForReading.readabilityHandler = nil
        try? stdinHandle?.close()
        if process?.isRunning == true {
            process?.terminate()
        }
        process = nil
        stdinHandle = nil
        stdoutPipe = nil
        isInitialized = false
        refreshInFlight = false
        emitConnectionState(.stopped)
    }

    private func sendInitializeLocked() {
        let params: [String: Any] = [
            "clientInfo": [
                "name": "codex_usage_bar",
                "title": "Codex Usage Bar",
                "version": "1.0.0"
            ],
            "capabilities": [
                "experimentalApi": false
            ]
        ]
        let id = sendRequestLocked(method: "initialize", params: params)
        pendingRequests[id] = .initialize
        let initializingProcess = process
        queue.asyncAfter(deadline: .now() + initializeTimeout) { [weak self, weak initializingProcess] in
            guard let self,
                  let initializingProcess,
                  self.process === initializingProcess,
                  !self.isInitialized,
                  self.pendingRequests.removeValue(forKey: id) != nil else { return }
            self.hasReportedTerminationError = true
            self.emitError(CodexClientError.requestFailed("初始化 Codex App Server 超时"))
            initializingProcess.terminate()
        }
    }

    private func requestRefreshLocked() {
        guard isInitialized else {
            refreshRequested = true
            return
        }
        guard !refreshInFlight else {
            refreshRequested = true
            return
        }

        refreshRequested = false
        refreshInFlight = true
        refreshGeneration += 1
        let generation = refreshGeneration
        didReceiveRateLimitsThisRefresh = false
        rateLimitRefreshWarning = nil
        tokenUsageRefreshWarning = nil

        let rateID = sendRequestLocked(method: "account/rateLimits/read", params: nil)
        pendingRequests[rateID] = .rateLimits
        currentRefreshRequestIDs = [rateID]

        scheduleTimeoutLocked(
            requestID: rateID,
            kind: .rateLimits,
            generation: generation,
            after: rateLimitTimeout
        )
    }

    private func startTokenUsageRequestLocked() {
        guard refreshInFlight else { return }
        let usageID = sendRequestLocked(method: "account/usage/read", params: nil)
        pendingRequests[usageID] = .tokenUsage
        currentRefreshRequestIDs.insert(usageID)
        scheduleTimeoutLocked(
            requestID: usageID,
            kind: .tokenUsage,
            generation: refreshGeneration,
            after: tokenUsageTimeout
        )
    }

    private func scheduleTimeoutLocked(
        requestID: Int,
        kind: RequestKind,
        generation: Int,
        after delay: TimeInterval
    ) {
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self,
                  self.refreshInFlight,
                  self.refreshGeneration == generation,
                  self.currentRefreshRequestIDs.contains(requestID) else { return }

            self.pendingRequests.removeValue(forKey: requestID)
            switch kind {
            case .rateLimits:
                self.rateLimitRefreshWarning = CodexClientError.timeout
                self.cancelTokenUsageRequestLocked()
            case .tokenUsage:
                let message = self.didReceiveRateLimitsThisRefresh
                    ? "读取 token 活动超时；额度百分比仍可正常显示"
                    : "读取 token 活动超时"
                self.tokenUsageRefreshWarning = CodexClientError.requestFailed(message)
            case .initialize:
                break
            }
            self.finishRefreshRequestLocked(id: requestID)
        }
    }

    @discardableResult
    private func sendRequestLocked(method: String, params: [String: Any]?) -> Int {
        let id = nextRequestID
        nextRequestID += 1
        var payload: [String: Any] = ["id": id, "method": method]
        if let params { payload["params"] = params }
        writeJSONLocked(payload)
        return id
    }

    private func sendNotificationLocked(method: String) {
        writeJSONLocked(["method": method])
    }

    private func writeJSONLocked(_ object: [String: Any]) {
        guard !transportWriteFailed else { return }
        guard let stdinHandle else {
            handleTransportWriteFailureLocked("标准输入不可用")
            return
        }
        do {
            var data = try JSONSerialization.data(withJSONObject: object)
            data.append(0x0A)
            try stdinHandle.write(contentsOf: data)
        } catch {
            handleTransportWriteFailureLocked(error.localizedDescription)
        }
    }

    private func handleTransportWriteFailureLocked(_ message: String) {
        guard !transportWriteFailed else { return }
        transportWriteFailed = true
        hasReportedTerminationError = true
        emitError(CodexClientError.protocolError("写入 App Server 失败：\(message)"))
        if process?.isRunning == true {
            process?.terminate()
        } else {
            scheduleReconnectLocked()
        }
    }

    private func receiveLocked(_ data: Data) {
        receiveBuffer.append(data)
        while let newline = receiveBuffer.firstIndex(of: 0x0A) {
            let line = Data(receiveBuffer[..<newline])
            receiveBuffer.removeSubrange(...newline)
            guard !line.isEmpty else { continue }
            handleLineLocked(line)
        }
    }

    private func handleLineLocked(_ line: Data) {
        do {
            guard let object = try JSONSerialization.jsonObject(with: line) as? [String: Any] else {
                throw CodexClientError.protocolError("响应不是 JSON 对象")
            }

            if let method = object["method"] as? String {
                handleNotificationLocked(method: method)
                return
            }

            guard let id = (object["id"] as? NSNumber)?.intValue,
                  let kind = pendingRequests.removeValue(forKey: id) else {
                return
            }

            if let errorObject = object["error"] as? [String: Any] {
                let message = (errorObject["message"] as? String) ?? String(describing: errorObject)
                handleRequestFailureLocked(id: id, kind: kind, message: message)
                return
            }

            guard let result = object["result"] else {
                handleRequestFailureLocked(id: id, kind: kind, message: "响应缺少 result")
                return
            }
            let resultData = try JSONSerialization.data(withJSONObject: result)
            do {
                try handleResultLocked(id: id, kind: kind, data: resultData)
            } catch {
                handleRequestFailureLocked(
                    id: id,
                    kind: kind,
                    message: "响应格式不兼容：\(error.localizedDescription)"
                )
            }
        } catch {
            emitError(error)
        }
    }

    private func handleNotificationLocked(method: String) {
        if method == "account/rateLimits/updated" {
            // This notification is intentionally sparse. Refetch a complete snapshot instead
            // of replacing cached state with the partial payload.
            refreshRequested = true
            requestRefreshLocked()
        }
    }

    private func handleResultLocked(id: Int, kind: RequestKind, data: Data) throws {
        let decoder = JSONDecoder()
        switch kind {
        case .initialize:
            struct InitializeResult: Decodable { let userAgent: String? }
            serverUserAgent = try decoder.decode(InitializeResult.self, from: data).userAgent
            isInitialized = true
            reconnectAttempt = 0
            sendNotificationLocked(method: "initialized")
            emitConnectionState(.connected)
            requestRefreshLocked()

        case .rateLimits:
            latestRateLimits = try decoder.decode(RateLimitsResponse.self, from: data)
            latestRateLimitsFetchedAt = Date()
            didReceiveRateLimitsThisRefresh = true
            emitLatestSnapshotLocked()
            startTokenUsageRequestLocked()
            finishRefreshRequestLocked(id: id)

        case .tokenUsage:
            latestTokenUsage = try decoder.decode(TokenUsageResponse.self, from: data)
            latestTokenUsageFetchedAt = Date()
            if didReceiveRateLimitsThisRefresh {
                emitLatestSnapshotLocked()
            }
            finishRefreshRequestLocked(id: id)
        }
    }

    private func handleRequestFailureLocked(id: Int, kind: RequestKind, message: String) {
        let error = CodexClientError.requestFailed(message)
        switch kind {
        case .initialize:
            hasReportedTerminationError = true
            emitError(error)
            process?.terminate()
        case .rateLimits:
            rateLimitRefreshWarning = error
            cancelTokenUsageRequestLocked()
            finishRefreshRequestLocked(id: id)
        case .tokenUsage:
            tokenUsageRefreshWarning = error
            finishRefreshRequestLocked(id: id)
        }
    }

    private func finishRefreshRequestLocked(id: Int) {
        currentRefreshRequestIDs.remove(id)
        guard currentRefreshRequestIDs.isEmpty else { return }

        refreshInFlight = false
        if let warning = rateLimitRefreshWarning ?? tokenUsageRefreshWarning {
            emitError(warning)
        }
        rateLimitRefreshWarning = nil
        tokenUsageRefreshWarning = nil

        if refreshRequested {
            requestRefreshLocked()
        }
    }

    private func cancelTokenUsageRequestLocked() {
        let tokenRequestIDs = currentRefreshRequestIDs.filter { requestID in
            guard let kind = pendingRequests[requestID] else { return false }
            if case .tokenUsage = kind { return true }
            return false
        }
        for requestID in tokenRequestIDs {
            pendingRequests.removeValue(forKey: requestID)
            currentRefreshRequestIDs.remove(requestID)
        }
    }

    private func emitLatestSnapshotLocked() {
        guard let rateLimits = latestRateLimits else { return }
        let snapshot = UsageSnapshot(
            rateLimits: rateLimits,
            tokenUsage: latestTokenUsage,
            fetchedAt: latestRateLimitsFetchedAt ?? Date(),
            tokenUsageFetchedAt: latestTokenUsageFetchedAt,
            serverUserAgent: serverUserAgent
        )
        emitSnapshot(snapshot)
    }

    private func processDidTerminateLocked(_ endedProcess: Process) {
        guard process === endedProcess else { return }
        stdoutPipe?.fileHandleForReading.readabilityHandler = nil
        process = nil
        stdinHandle = nil
        stdoutPipe = nil
        isInitialized = false
        refreshInFlight = false
        currentRefreshRequestIDs.removeAll()
        pendingRequests.removeAll()
        let shouldEmitDisconnectError = !hasReportedTerminationError
        hasReportedTerminationError = false

        if intentionalStop || !shouldRun {
            emitConnectionState(.stopped)
            return
        }

        if shouldEmitDisconnectError {
            emitError(CodexClientError.disconnected)
        }
        scheduleReconnectLocked()
    }

    private func scheduleReconnectLocked() {
        guard shouldRun else { return }
        reconnectAttempt += 1
        let delay = min(60.0, pow(2.0, Double(min(reconnectAttempt - 1, 5))))
        emitConnectionState(.reconnecting)
        reconnectWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            guard let self, self.shouldRun, self.process?.isRunning != true else { return }
            self.reconnectWorkItem = nil
            self.startLocked(isReconnect: true)
        }
        reconnectWorkItem = workItem
        queue.asyncAfter(deadline: .now() + delay, execute: workItem)
    }

    private func emitSnapshot(_ snapshot: UsageSnapshot) {
        DispatchQueue.main.async { [weak self] in
            self?.onSnapshot?(snapshot)
        }
    }

    private func emitError(_ error: Error) {
        DispatchQueue.main.async { [weak self] in
            self?.onError?(error)
        }
    }

    private func emitConnectionState(_ state: CodexConnectionState) {
        DispatchQueue.main.async { [weak self] in
            self?.onConnectionStateChange?(state)
        }
    }
}
