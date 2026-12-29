import Foundation
import XCTest
@testable import FyluroCore

final class CaptureDateParserTests: XCTestCase {
    func testVideoParserResolvesDSTSpringForwardGaps() throws {
        let newYork = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let nyParser = VideoCreationDateParser(timeZone: newYork)
        var nyCalendar = Calendar(identifier: .gregorian)
        nyCalendar.timeZone = newYork

        for sample in ["2025-03-09T02:30:00", "2025-03-09 02:30:00", "2025:03:09 02:30:00"] {
            let parsed = try XCTUnwrap(nyParser.parse(sample), "Failed to parse \(sample)")
            let components = nyCalendar.dateComponents([.year, .month, .day], from: parsed)
            XCTAssertEqual(components.year, 2025)
            XCTAssertEqual(components.month, 3)
            XCTAssertEqual(components.day, 9)
        }

        let athens = try XCTUnwrap(TimeZone(identifier: "Europe/Athens"))
        let athensParser = VideoCreationDateParser(timeZone: athens)
        var athensCalendar = Calendar(identifier: .gregorian)
        athensCalendar.timeZone = athens

        let parsedAthens = try XCTUnwrap(athensParser.parse("2025-03-30T03:30:00"))
        let athensComponents = athensCalendar.dateComponents([.year, .month, .day], from: parsedAthens)
        XCTAssertEqual(athensComponents.year, 2025)
        XCTAssertEqual(athensComponents.month, 3)
        XCTAssertEqual(athensComponents.day, 30)
    }

    func testVideoParserSupportsExplicitOffsetsAndFractionalSeconds() throws {
        let parser = VideoCreationDateParser()

        let spacedOffset = try XCTUnwrap(parser.parse("2025:01:15 12:34:56 +02:00"))
        XCTAssertEqual(Int(spacedOffset.timeIntervalSince1970), 1_736_937_296)

        let compactOffset = try XCTUnwrap(parser.parse("2025-01-15T12:34:56+0200"))
        XCTAssertEqual(Int(compactOffset.timeIntervalSince1970), 1_736_937_296)

        let negativeOffset = try XCTUnwrap(parser.parse("2025-01-15 05:34:56-05:00"))
        XCTAssertEqual(Int(negativeOffset.timeIntervalSince1970), 1_736_937_296)

        let hourOnlyOffset = try XCTUnwrap(parser.parse("2025-01-15T12:34:56+02"))
        XCTAssertEqual(Int(hourOnlyOffset.timeIntervalSince1970), 1_736_937_296)

        let fractionalUTC = try XCTUnwrap(parser.parse("2025-01-15T10:34:56.123Z"))
        XCTAssertEqual(fractionalUTC.timeIntervalSince1970, 1_736_937_296.123, accuracy: 0.0005)
    }

    func testRejectsInvalidDatesOffsetsAndTrailingGarbage() {
        let videoParser = VideoCreationDateParser()
        XCTAssertNil(videoParser.parse("0000-00-00T00:00:00Z"))
        XCTAssertNil(videoParser.parse("2025-02-29T12:00:00Z"))
        XCTAssertNil(videoParser.parse("2025-01-15T12:34:56+25:00"))
        XCTAssertNil(videoParser.parse("2025-01-15T12:34:56+02:60"))
        XCTAssertNil(videoParser.parse("2025-01-15T12:34:56Z extra"))
        XCTAssertNil(videoParser.parse("2025-01-15T12:34:56."))
        XCTAssertNil(videoParser.parse("2025-01:15T12:34:56Z"))
        XCTAssertNotNil(videoParser.parse("2024-02-29T12:00:00Z"))

        let exifParser = ExifDateParser()
        XCTAssertNil(exifParser.parse("2025-01-15 12:34:56"))
        XCTAssertNil(exifParser.parse("2025:01:15T12:34:56"))
        XCTAssertNotNil(exifParser.parse("2025:01:15 12:34:56 +02:00"))
    }
}
