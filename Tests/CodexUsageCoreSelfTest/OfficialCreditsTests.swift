import CodexUsageCore
import Foundation
import AppKit
@preconcurrency import WebKit

func runOfficialCreditsTests() throws {
    let now = ISO8601DateFormatter().date(from: "2026-11-02T09:55:00Z")!
    let text = """
    Billing
    Credit grants
    Credit Grants
    USD
    $0.01 / $194.00
    RECEIVED
    STATE
    BALANCE
    EXPIRES
    Oct 29, 2026
    Available
    $193.99 / $194.00
    Nov 28, 2026
    Personal
    Organization
    """
    let snapshot = try OfficialCreditParser.parse(text: text, organization: "Personal", at: now)
    try expect(snapshot.totalUSD == 194 && snapshot.remainingUSD == Decimal(string: "193.99"), "billing total and remaining are actual grant amounts")
    try expect(snapshot.nextExpiry == "2026-11-28" && snapshot.grants.first?.received == "2026-10-29", "billing dates preserve dates without inventing exact times")
    try expect(snapshot.checkedAt == now && snapshot.origin == .webpage && snapshot.organization == "Personal", "sync provenance and organization are preserved")
    var refill = MonthlyRefill()
    let zone = TimeZone(secondsFromGMT: 28800)!
    let boundary = ISO8601DateFormatter().date(from: "2026-12-28T03:00:00Z")!
    let before = refill.cycle(at: boundary.addingTimeInterval(-1), zone: zone)
    try expect(before.next == boundary, "local 11am is the exact refill boundary")
    let full = refill.baseline(for: snapshot, at: boundary, zone: zone)
    try expect(full.checkedAt == boundary && full.remainingUSD == 194 && full.nextExpiry == "2027-01-28", "catch up after skipped months")
    var synced = snapshot
    synced.checkedAt = boundary.addingTimeInterval(1)
    try expect(refill.baseline(for: synced, at: boundary.addingTimeInterval(60), zone: zone) == synced, "later sync wins")
    refill.day = 31
    refill.minutes = 825
    let feb = ISO8601DateFormatter().date(from: "2027-02-28T05:45:00Z")!
    try expect(refill.cycle(at: feb, zone: zone).start == feb && refill.cycle(at: feb, zone: zone).next == feb.addingTimeInterval(31 * 86400), "short month clamps without drift")
    refill.enabled = false
    try expect(refill.baseline(for: snapshot, at: boundary, zone: zone) == snapshot, "disabled preserves official balance")
    let many = text.replacingOccurrences(of: "Personal\nOrganization", with: """
    Oct 28, 2026
    Expired
    $5.00 / $10.00
    Oct 30, 2026
    November 1, 2026
    Available
    $1,000.01 / $1,100.00
    Nov 10, 2026
    Nov 2, 2026
    Available
    $20.00 / $20.00
    Never
    """)
    let multiple = try OfficialCreditParser.parse(text: many, organization: "Personal", at: now)
    try expect(multiple.totalUSD == 1314 && multiple.remainingUSD == 1214, "expired grants excluded and active grants combined with decimal precision")
    try expect(multiple.nextExpiry == "2026-11-10" && multiple.expiryCount == 2, "nearest expiry across grants and nonexpiring credit")
    let expiredNow = ISO8601DateFormatter().date(from: "2026-11-28T00:00:00Z")!
    var utc = Calendar(identifier: .gregorian); utc.timeZone = TimeZone(secondsFromGMT: 0)!
    try expect(!snapshot.expiryNeedsRefresh(now: now, calendar: utc) && snapshot.expiryNeedsRefresh(now: expiredNow, calendar: utc), "past-dated balance is explicitly marked for resync")
    try expect(snapshot.remainingUSD == Decimal(string: "193.99"), "expiration does not fabricate an updated numeric balance")
    try expect(OfficialCreditParser.isCreditPage(OfficialCreditParser.pageURL), "accept official credit grants page")
    for bad in ["https://platform.openai.com.evil.test/settings/organization/billing/credit-grants", "http://platform.openai.com/settings/organization/billing/credit-grants", "https://platform.openai.com:8443/settings/organization/billing/credit-grants", "https://platform.openai.com/login"] {
        try expect(!OfficialCreditParser.isCreditPage(URL(string: bad)!), "reject untrusted origin or wrong page")
    }
    for bad in [text.replacingOccurrences(of: "$193.99", with: "$200.00"), text.replacingOccurrences(of: "Nov 28, 2026", with: "not known"), text + "\nOct 30, 2026\nUnknown status\n$1.00 / $2.00\nNov 30, 2026", "Sign in to your account"] {
        var rejected = false
        do { _ = try OfficialCreditParser.parse(text: bad, organization: "Personal", at: now) } catch { rejected = true }
        try expect(rejected, "reject malformed and partial pages instead of silently changing financial totals")
    }
    var rejected = false
    do { _ = try OfficialCreditParser.parse(text: text, organization: "", at: now) } catch { rejected = true }
    try expect(rejected, "organization scope required")
    let encoded = try JSONEncoder().encode(snapshot)
    let restored = try JSONDecoder().decode(OfficialCreditSnapshot.self, from: encoded)
    try expect(restored == snapshot, "credits survive restart without credentials")
    try expect(!String(data: encoded, encoding: .utf8)!.contains("cookie"), "snapshot contains no browser session")
}

// Exercise the actual DOM extraction script in WebKit with an isolated local fixture.
// No account session, network API, or other browser's data is used.
@MainActor private final class CreditFixturePage: NSObject, WKNavigationDelegate {
    var loaded = false
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { loaded = true }
}
@MainActor func runCreditWebFixtureTests() throws {
    _ = NSApplication.shared
    let config = WKWebViewConfiguration(); config.websiteDataStore = .nonPersistent()
    let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), configuration: config)
    let delegate = CreditFixturePage(); view.navigationDelegate = delegate
    let html = """
    <!doctype html><html><body>
    <h1>Credit Grants</h1><p>$0.01 / $194.00</p>
    <table><tr><th>RECEIVED</th><th>STATE</th><th>BALANCE</th><th>EXPIRES</th></tr>
    <tr><td>Oct 29, 2026</td><td>Available</td><td>$193.99 / $194.00</td><td>Nov 28, 2026</td></tr></table>
    <button id="next" aria-label="Next page" disabled>Next</button>
    <aside><div>Personal</div><div>Organization</div></aside>
    </body></html>
    """
    view.loadHTMLString(html, baseURL: URL(string: "https://fixture.invalid/"))
    let deadline = Date().addingTimeInterval(12)
    while !delegate.loaded && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
    try expect(delegate.loaded, "WebKit billing fixture loaded")
    func evaluate(_ script: String) throws -> Any? {
        var answer: Result<Any?, Error>?
        view.evaluateJavaScript(script) { value, error in answer = error.map { .failure($0) } ?? .success(value) }
        let deadline = Date().addingTimeInterval(5)
        while answer == nil && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
        guard let answer else { throw SelfTestError.failed("WebKit DOM extraction timed out") }
        return try answer.get()
    }
    let raw = try evaluate(OfficialCreditPage.visiblePageScript) as! String
    let page = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as! [String: Any]
    try expect(page["organization"] as? String == "Personal" && page["hasMoreRows"] as? Bool == false, "actual DOM script identifies organization and completed table")
    let parsed = try OfficialCreditParser.parse(text: page["text"] as! String, organization: page["organization"] as! String)
    try expect(parsed.remainingUSD == Decimal(string: "193.99") && parsed.nextExpiry == "2026-11-28", "actual WebKit visible text parses into credit snapshot")
    _ = try evaluate("document.getElementById('next').disabled = false")
    let paginated = try evaluate(OfficialCreditPage.visiblePageScript) as! String
    let next = try JSONSerialization.jsonObject(with: Data(paginated.utf8)) as! [String: Any]
    try expect(next["hasMoreRows"] as? Bool == true, "refuse an enabled next-page button rather than import partial credits")
    view.stopLoading()
    print("Official credits checks passed: exact amounts, dates, grant scopes, stale balance, actual WebKit extraction and pagination detection")
}
