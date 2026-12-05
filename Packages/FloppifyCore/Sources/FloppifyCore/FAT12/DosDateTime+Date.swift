import Foundation

extension DosDateTime {
    /// The local time of `date` in `timeZone`, forced into 1980 to 2107.
    /// Odd seconds round down; that is not counted as clamping.
    static func clamping(_ date: Date, timeZone: TimeZone) -> (value: DosDateTime, clamped: Bool) {
        let parts = calendar(timeZone).dateComponents(
            [.era, .year, .month, .day, .hour, .minute, .second], from: date
        )
        let year = parts.era == 0 ? 0 : parts.year ?? 0
        if year < 1980 { return (DosDateTime(rawDate: 0x0021, rawTime: 0), true) }
        if year > 2107 { return (DosDateTime(rawDate: 0xFF9F, rawTime: 0xBF7D), true) }
        let value = DosDateTime(
            year: year, month: parts.month ?? 1, day: parts.day ?? 1,
            hour: parts.hour ?? 0, minute: parts.minute ?? 0, second: min(parts.second ?? 0, 59)
        )
        return value.map { ($0, false) } ?? (DosDateTime(rawDate: 0x0021, rawTime: 0), true)
    }

    /// The moment these fields name in `timeZone`; nil if they are invalid.
    func date(in timeZone: TimeZone) -> Date? {
        guard isValid else { return nil }
        return Self.calendar(timeZone).date(from: DateComponents(
            year: year, month: month, day: day, hour: hour, minute: minute, second: second
        ))
    }

    private static func calendar(_ timeZone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }
}
