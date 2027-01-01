import Foundation

public enum BrowserCreditBridge {
    public static let hostName = "com.leocyan.codexusagebar.credits"
    public static let extensionID = "jlmjlmkimklglhgbhgnjobfcljgdldpb"
    public static let origin = "chrome-extension://" + extensionID + "/"
    public static let notification = "com.leocyan.CodexUsageBar.creditsUpdated"
    public static let maximumMessageSize = 524_288
    public static var cacheURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("CodexUsageBar/official-credits.json")
    }
    private struct Request: Decodable {
        var operation: String
        var page: Page
        var confirmed: Bool?
    }
    private struct Page: Decodable { var url: String; var text: String; var organization: String; var hasMoreRows: Bool }
    public static func handle(_ data: Data, caller: String, cacheURL: URL = cacheURL, now: Date = Date()) throws -> [String: String] {
        guard caller == origin else { throw failure("扩展来源未授权。") }
        guard data.count > 0, data.count <= maximumMessageSize else { throw failure("扩展消息过大或为空。") }
        let request: Request
        do { request = try JSONDecoder().decode(Request.self, from: data) }
        catch { throw failure("扩展消息格式无效。") }
        guard ["preview", "sync"].contains(request.operation), let url = URL(string: request.page.url), OfficialCreditParser.isCreditPage(url), !request.page.hasMoreRows else { throw failure("只接收完整的官方 Credit grants 页面；存在分页时请先核对完整记录。") }
        var snapshot = try OfficialCreditParser.parse(text: request.page.text, organization: request.page.organization, at: now)
        snapshot.origin = .browserExtension
        if request.operation == "sync" {
            if request.confirmed != true {
                let previous = (try? Data(contentsOf: cacheURL)).flatMap { try? JSONDecoder().decode(OfficialCreditSnapshot.self, from: $0) }
                guard previous?.origin == .browserExtension && previous?.organization == snapshot.organization else { throw failure("首次同步或账单组织变化，请在扩展中手动确认当前组织。") }
            }
            let bytes = try JSONEncoder().encode(snapshot)
            try FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            // Keep financial records private, including the atomic write's temporary file.
            let previousMask = umask(0o077)
            defer { umask(previousMask) }
            try bytes.write(to: cacheURL, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: cacheURL.path)
        }
        return ["ok": "true", "organization": snapshot.organization,
                "totalUSD": NSDecimalNumber(decimal: snapshot.totalUSD).stringValue,
                "remainingUSD": NSDecimalNumber(decimal: snapshot.remainingUSD).stringValue,
                "expires": snapshot.nextExpiry ?? "", "checkedAt": ISO8601DateFormatter().string(from: now)]
    }
    private static func failure(_ message: String) -> Error { APIUsageError.message(message) }
}
