import Foundation

public struct MonthlyRefill: Codable, Equatable {
    public var enabled = true
    public var day = 28
    public var minutes = 660
    public init() {}

    public func cycle(at now: Date, zone: TimeZone = .current) -> (start: Date, next: Date) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let month = calendar.dateInterval(of: .month, for: now)!.start
        func boundary(_ offset: Int) -> Date {
            let first = calendar.date(byAdding: .month, value: offset, to: month)!
            let last = calendar.range(of: .day, in: .month, for: first)!.count
            let date = calendar.date(byAdding: .day, value: min(last, max(1, day)) - 1, to: first)!
            let time = min(1439, max(0, minutes))
            return calendar.date(bySettingHour: time / 60, minute: time % 60, second: 0, of: date)!
        }
        let current = boundary(0)
        return now < current ? (boundary(-1), current) : (current, boundary(1))
    }

    public func baseline(for record: OfficialCreditSnapshot, at now: Date, zone: TimeZone = .current) -> OfficialCreditSnapshot {
        let period = cycle(at: now, zone: zone)
        guard enabled, record.checkedAt < period.start, record.totalUSD > 0 else { return record }
        let date = Date.ISO8601FormatStyle(timeZone: zone).year().month().day()
        let grant = OfficialCreditGrant(received: period.start.formatted(date), state: "Available",
            remainingUSD: record.totalUSD, totalUSD: record.totalUSD, expires: period.next.formatted(date))
        return OfficialCreditSnapshot(organization: record.organization, grants: [grant],
            checkedAt: period.start, origin: .monthlyRefill)
    }
}
