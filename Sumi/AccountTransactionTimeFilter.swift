import Foundation

enum AccountTransactionTimeFilter {
    static func contains(_ date: Date, range: String, now: Date = .now, selectedMonth: Date,
                         customStart: Date, customEnd: Date, calendar: Calendar = .autoupdatingCurrent) -> Bool {
        guard let interval = interval(range: range, now: now, selectedMonth: selectedMonth,
                                      customStart: customStart, customEnd: customEnd, calendar: calendar) else { return true }
        return date >= interval.start && date < interval.end
    }

    static func interval(range: String, now: Date = .now, selectedMonth: Date,
                         customStart: Date, customEnd: Date,
                         calendar: Calendar = .autoupdatingCurrent) -> DateInterval? {
        let interval: DateInterval?
        switch range {
        case "thisMonth": interval = calendar.dateInterval(of: .month, for: now)
        case "lastMonth":
            interval = calendar.date(byAdding: .month, value: -1, to: now).flatMap { calendar.dateInterval(of: .month, for: $0) }
        case "thisYear": interval = calendar.dateInterval(of: .year, for: now)
        case "selectedMonth": interval = calendar.dateInterval(of: .month, for: selectedMonth)
        case "custom":
            let start = calendar.startOfDay(for: customStart)
            let end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: customEnd)) ?? customEnd
            interval = DateInterval(start: start, end: end)
        default: interval = nil
        }
        return interval
    }
}
