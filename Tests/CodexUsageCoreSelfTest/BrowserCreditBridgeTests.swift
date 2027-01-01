import CodexUsageCore
import Foundation

func runBrowserCreditBridgeTests() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("credit-bridge-test-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let cache = folder.appendingPathComponent("credits.json")
    let now = Date(timeIntervalSince1970: 1793610000)
    let text = "RECEIVED\nSTATE\nBALANCE\nEXPIRES\nOct 29, 2026\nAvailable\n$193.99 / $194.00\nNov 28, 2026"
    func message(operation: String = "sync", organization: String = "Personal", confirmed: Bool = true, url: String = OfficialCreditParser.pageURL.absoluteString, more: Bool = false, body: String? = nil) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["operation": operation, "confirmed": confirmed,
            "page": ["url": url, "organization": organization, "text": body ?? text, "hasMoreRows": more]])
    }
    func reject(_ data: Data, caller: String = BrowserCreditBridge.origin) throws {
        let before = try? Data(contentsOf: cache)
        var failed = false
        do { _ = try BrowserCreditBridge.handle(data, caller: caller, cacheURL: cache, now: now) } catch { failed = true }
        try expect(failed, "untrusted or incomplete bridge messages rejected")
        try expect((try? Data(contentsOf: cache)) == before, "failed bridge updates preserve previous record byte for byte")
    }
    try reject(message(), caller: "chrome-extension://untrusted/")
    try reject(message(confirmed: false))
    let preview = try BrowserCreditBridge.handle(message(operation: "preview"), caller: BrowserCreditBridge.origin, cacheURL: cache, now: now)
    try expect(preview["remainingUSD"] == "193.99" && !FileManager.default.fileExists(atPath: cache.path), "preview validates without writing financial records")
    let result = try BrowserCreditBridge.handle(message(), caller: BrowserCreditBridge.origin, cacheURL: cache, now: now)
    try expect(result["ok"] == "true" && result["totalUSD"] == "194" && result["expires"] == "2026-11-28", "bridge returns exact native totals and calendar dates")
    let snapshot = try JSONDecoder().decode(OfficialCreditSnapshot.self, from: Data(contentsOf: cache))
    try expect(snapshot.origin == .browserExtension && snapshot.checkedAt == now, "native bridge stamps its own provenance and time")
    let permissions = try FileManager.default.attributesOfItem(atPath: cache.path)[.posixPermissions] as! NSNumber
    try expect(permissions.intValue == 0o600, "financial cache remains readable only by its owner")
    _ = try BrowserCreditBridge.handle(message(confirmed: false), caller: BrowserCreditBridge.origin, cacheURL: cache, now: now)
    try reject(message(organization: "Another organization", confirmed: false))
    try reject(message(url: "https://platform.openai.com/settings/organization/api-keys"))
    try reject(message(url: "https://platform.openai.com.evil.test/settings/organization/billing/credit-grants"))
    try reject(message(more: true))
    try reject(message(body: "Sign in"))
    try reject(Data(repeating: 0, count: BrowserCreditBridge.maximumMessageSize + 1))
    let bytes = try Data(contentsOf: cache)
    try expect(!String(data: bytes, encoding: .utf8)!.contains("RECEIVED"), "raw webpage text is never stored")
    print("Browser bridge checks passed: origin, scope confirmation, completeness, atomic cache, exact amounts and private file permissions")
}
