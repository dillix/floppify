/// Attribute byte of a directory entry.
public struct Fat12Attributes: OptionSet, Sendable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    public static let readOnly = Fat12Attributes(rawValue: 0x01)
    public static let hidden = Fat12Attributes(rawValue: 0x02)
    public static let system = Fat12Attributes(rawValue: 0x04)
    public static let volumeLabel = Fat12Attributes(rawValue: 0x08)
    public static let directory = Fat12Attributes(rawValue: 0x10)
    public static let archive = Fat12Attributes(rawValue: 0x20)
}
