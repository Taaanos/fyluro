import Foundation

public struct VideoCreationDateParser: Sendable {
    private let parser: CaptureDateParser

    public init(timeZone: TimeZone = .current) {
        self.parser = CaptureDateParser(style: .video, timeZone: timeZone)
    }

    public func parse(_ rawValue: String) -> Date? {
        parser.parse(rawValue)
    }
}
