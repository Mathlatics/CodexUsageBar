import Foundation

/// Calendar dates from the billing website, without inventing a time or timezone.
public struct OfficialCreditGrant: Codable, Equatable, Identifiable {
    public var received: String
    public var state: String
    public var remainingUSD: Decimal
    public var totalUSD: Decimal
    public var expires: String?
    public var id: String { received + ":" + (expires ?? "never") + ":" + state }
    public var available: Bool { state.lowercased() == "available" }
    public init(received: String, state: String, remainingUSD: Decimal, totalUSD: Decimal, expires: String?) {
        self.received = received; self.state = state; self.remainingUSD = remainingUSD
        self.totalUSD = totalUSD; self.expires = expires
    }
}

public struct OfficialCreditSnapshot: Codable, Equatable {
    public enum Origin: String, Codable { case webpage, verifiedRecord, browserExtension, monthlyRefill }
    public var organization: String
    public var grants: [OfficialCreditGrant]
    public var checkedAt: Date
    public var origin: Origin
    public init(organization: String, grants: [OfficialCreditGrant], checkedAt: Date, origin: Origin) {
        self.organization = organization; self.grants = grants; self.checkedAt = checkedAt; self.origin = origin
    }
    public var totalUSD: Decimal { grants.filter(\.available).reduce(0) { $0 + $1.totalUSD } }
    public var remainingUSD: Decimal { grants.filter(\.available).reduce(0) { $0 + $1.remainingUSD } }
    public var nextExpiry: String? { grants.filter { $0.available && $0.remainingUSD > 0 }.compactMap(\.expires).min() }
    public var expiryCount: Int { Set(grants.filter { $0.available && $0.remainingUSD > 0 }.compactMap(\.expires)).count }
    public func expiryNeedsRefresh(now: Date = Date(), calendar: Calendar = .current) -> Bool {
        // The source only supplies a date: warn on that local calendar day, not a made-up exact expiry instant.
        guard let nextExpiry else { return false }
        let parts = calendar.dateComponents([.year, .month, .day], from: now)
        guard let y = parts.year, let m = parts.month, let d = parts.day else { return false }
        return nextExpiry <= String(format: "%04d-%02d-%02d", y, m, d)
    }
    public var fractionUsed: Double {
        guard totalUSD > 0 else { return 0 }
        return min(1, max(0, NSDecimalNumber(decimal: (totalUSD - remainingUSD) / totalUSD).doubleValue))
    }
}

public enum OfficialCreditParser {
    public static let pageURL = URL(string: "https://platform.openai.com/settings/organization/billing/credit-grants")!
    public static func isCreditPage(_ url: URL) -> Bool {
        url.scheme == "https" && url.host == "platform.openai.com" && (url.port == nil || url.port == 443) && url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")) == "settings/organization/billing/credit-grants"
    }
    public static func parse(text: String, organization: String, at: Date = Date()) throws -> OfficialCreditSnapshot {
        guard text.count <= 100_000, !organization.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, organization.count <= 150 else { throw failure() }
        let header = try NSRegularExpression(pattern: #"RECEIVED\s+STATE\s+BALANCE\s+EXPIRES"#, options: .caseInsensitive)
        let full = text as NSString
        guard let headers = header.firstMatch(in: text, range: NSRange(location: 0, length: full.length)) else { throw failure() }
        let table = full.substring(from: headers.range.upperBound)
        let source = table as NSString
        let day = #"(?:[A-Za-z]{3,9}\s+\d{1,2},\s*\d{4}|\d{4}-\d{2}-\d{2})"#
        let money = #"(?:US\s*)?\$\s*([0-9]+(?:,[0-9]{3})*(?:\.[0-9]{1,8})?)"#
        let row = try NSRegularExpression(pattern: "(" + day + #")\s+(Available|Expired|Exhausted|Used|Pending|Inactive)\s+"# + money + #"\s*/\s*"# + money + #"\s+("# + day + "|Never|Does not expire|—|-)", options: .caseInsensitive)
        let matches = row.matches(in: table, range: NSRange(location: 0, length: source.length))
        // Refuse an unknown/partially loaded table rather than present an incomplete balance.
        let fractions = try NSRegularExpression(pattern: money + #"\s*/\s*"# + money)
        guard !matches.isEmpty, matches.count <= 1000, matches.count == fractions.numberOfMatches(in: table, range: NSRange(location: 0, length: source.length)) else { throw failure() }
        var grants: [OfficialCreditGrant] = []
        for match in matches {
            let received = try date(source.substring(with: match.range(at: 1)))
            let state = source.substring(with: match.range(at: 2))
            guard let remaining = amount(source.substring(with: match.range(at: 3))), let total = amount(source.substring(with: match.range(at: 4))), total >= 0, remaining >= 0, remaining <= total else { throw failure() }
            let rawExpiry = source.substring(with: match.range(at: 5))
            let expires = ["never", "does not expire", "—", "-"].contains(rawExpiry.lowercased()) ? nil : try date(rawExpiry)
            grants.append(OfficialCreditGrant(received: received, state: state, remainingUSD: remaining, totalUSD: total, expires: expires))
        }
        return OfficialCreditSnapshot(organization: organization.trimmingCharacters(in: .whitespacesAndNewlines), grants: grants, checkedAt: at, origin: .webpage)
    }
    private static func amount(_ value: String) -> Decimal? { Decimal(string: value.replacingOccurrences(of: ",", with: ""), locale: Locale(identifier: "en_US_POSIX")) }
    public static func date(_ value: String) throws -> String {
        let clean = value.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        for format in ["MMM d, yyyy", "MMMM d, yyyy", "yyyy-MM-dd"] {
            let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.calendar = Calendar(identifier: .gregorian)
            f.timeZone = TimeZone(secondsFromGMT: 0); f.dateFormat = format; f.isLenient = false
            if let parsed = f.date(from: clean) {
                f.dateFormat = "yyyy-MM-dd"; return f.string(from: parsed)
            }
        }
        throw failure()
    }
    private static func failure() -> Error { APIUsageError.message("额度页面尚未完整加载，或网页格式已变化；保留上次记录。请在软件内打开 Credit grants 核对（目前支持英文页面）。") }
}

public enum OfficialCreditPage {
    public static let visiblePageScript = #"""
        (() => {
          const text = document.body?.innerText ?? '';
          const lines = text.split('\n').map(x => x.trim()).filter(Boolean);
          let organization = '';
          for (let i = lines.length - 1; i >= 1; --i) {
            if (lines[i] === 'Organization') { organization = lines[i-1]; break; }
            if (lines[i].endsWith(' Organization')) { organization = lines[i].slice(0, -13); break; }
          }
          const hasMoreRows = Array.from(document.querySelectorAll('button,[role="button"]')).some(b =>
            !b.disabled && b.getAttribute('aria-disabled') !== 'true' &&
            /^(next(?: page)?|load more)$/i.test((b.getAttribute('aria-label') || b.innerText || '').trim()));
          return JSON.stringify({url: location.href, text: text.slice(0,100001), organization, hasMoreRows});
        })()
        """#
}
