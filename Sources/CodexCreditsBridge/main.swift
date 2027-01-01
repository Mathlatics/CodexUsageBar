import CodexUsageCore
import Foundation

func readExactly(_ count: Int) throws -> Data? {
    var result = Data()
    while result.count < count {
        guard let chunk = try FileHandle.standardInput.read(upToCount: count - result.count), !chunk.isEmpty else {
            if result.isEmpty { return nil }
            throw APIUsageError.message("扩展消息未传输完整。")
        }
        result.append(chunk)
    }
    return result
}
func respond(_ payload: [String: String]) {
    guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]) else { return }
    let count = UInt32(data.count)
    var packet = Data([UInt8(count & 255), UInt8((count >> 8) & 255), UInt8((count >> 16) & 255), UInt8((count >> 24) & 255)])
    packet.append(data)
    try? FileHandle.standardOutput.write(contentsOf: packet)
}
let caller = CommandLine.arguments.dropFirst().first ?? ""
guard caller == BrowserCreditBridge.origin else { respond(["ok": "false", "error": "扩展来源未授权。"]); exit(1) }
do {
    if let header = try readExactly(4) {
        let bytes = Array(header)
        let length = Int(bytes[0]) | (Int(bytes[1]) << 8) | (Int(bytes[2]) << 16) | (Int(bytes[3]) << 24)
        guard length > 0, length <= BrowserCreditBridge.maximumMessageSize, let body = try readExactly(length) else { throw APIUsageError.message("扩展消息无效或过大。") }
        let result = try BrowserCreditBridge.handle(body, caller: caller)
        respond(result)
        DistributedNotificationCenter.default().postNotificationName(Notification.Name(BrowserCreditBridge.notification), object: nil, userInfo: nil, deliverImmediately: true)
    }
} catch {
    let message = (error as? APIUsageError)?.localizedDescription ?? "本机额度记录更新失败，请检查用量 App 的安装和文件权限。"
    respond(["ok": "false", "error": message])
    exit(1)
}
