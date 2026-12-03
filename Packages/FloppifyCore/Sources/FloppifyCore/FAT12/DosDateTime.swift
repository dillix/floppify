import Foundation

/// A FAT timestamp: calendar fields as written on disk, with no time zone.
public struct DosDateTime: Equatable, Sendable {
    /// The words as stored, kept even when the fields are invalid.
    public let rawDate: UInt16
    public let rawTime: UInt16

    public var year: Int { 1980 + Int(rawDate >> 9) }
    public var month: Int { Int(rawDate >> 5) & 0x0F }
    public var day: Int { Int(rawDate) & 0x1F }
    public var hour: Int { Int(rawTime >> 11) }
    public var minute: Int { Int(rawTime >> 5) & 0x3F }
    /// Two-second resolution.
    public var second: Int { (Int(rawTime) & 0x1F) * 2 }

    public init(rawDate: UInt16, rawTime: UInt16) {
        self.rawDate = rawDate
        self.rawTime = rawTime
    }

    /// Nil if the fields do not name a moment between 1980 and 2107.
    /// An odd second is rounded down.
    public init?(year: Int, month: Int, day: Int, hour: Int = 0, minute: Int = 0, second: Int = 0) {
        guard (1980 ... 2107).contains(year), (1 ... 12).contains(month), (1 ... 31).contains(day),
              (0 ... 23).contains(hour), (0 ... 59).contains(minute), (0 ... 59).contains(second)
        else { return nil }
        rawDate = UInt16((year - 1980) << 9 | month << 5 | day)
        rawTime = UInt16(hour << 11 | minute << 5 | second / 2)
        guard isValid else { return nil }
    }

    /// False for fields no calendar has, such as month 13 or February 30.
    public var isValid: Bool {
        guard (1 ... 12).contains(month), hour < 24, minute < 60, second < 60 else { return false }
        let leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
        let days = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        return (1 ... days[month - 1]).contains(day)
    }

    /// The current local time, clamped to the FAT year range.
    public static func now() -> DosDateTime {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: Date())
        return DosDateTime(
            year: min(max(parts.year ?? 1980, 1980), 2107),
            month: parts.month ?? 1, day: parts.day ?? 1,
            hour: parts.hour ?? 0, minute: parts.minute ?? 0, second: min(parts.second ?? 0, 59)
        ) ?? DosDateTime(rawDate: 0x0021, rawTime: 0)
    }
}
