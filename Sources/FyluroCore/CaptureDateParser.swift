import Foundation

public struct CaptureDateParser: Sendable {
    public enum Style: Sendable {
        case exif
        case video
    }

    private let style: Style
    private let timeZone: TimeZone

    public init(style: Style, timeZone: TimeZone = .current) {
        self.style = style
        self.timeZone = timeZone
    }

    public func parse(_ rawValue: String) -> Date? {
        let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else {
            return nil
        }

        let bytes = Array(value.utf8)
        guard bytes.count >= 19 else {
            return nil
        }

        guard isValidDateSeparator(bytes[4], bytes[7]),
              isValidDateTimeSeparator(bytes[10]),
              bytes[13] == 0x3A,
              bytes[16] == 0x3A else {
            return nil
        }

        guard let year = parseASCIIInt(bytes[0..<4]),
              let month = parseASCIIInt(bytes[5..<7]),
              let day = parseASCIIInt(bytes[8..<10]),
              let hour = parseASCIIInt(bytes[11..<13]),
              let minute = parseASCIIInt(bytes[14..<16]),
              let second = parseASCIIInt(bytes[17..<19]) else {
            return nil
        }

        guard year >= 1,
              (1...12).contains(month),
              (1...31).contains(day),
              (0...23).contains(hour),
              (0...59).contains(minute),
              (0...59).contains(second),
              isValidCalendarDay(year: year, month: month, day: day) else {
            return nil
        }

        var index = 19
        var fractionalSeconds: TimeInterval = 0
        if index < bytes.count, bytes[index] == 0x2E {
            index += 1
            let fractionStart = index
            var numerator: Int64 = 0
            var divisor: Int64 = 1
            while index < bytes.count, bytes[index] >= 0x30, bytes[index] <= 0x39 {
                if index - fractionStart < 9 {
                    numerator = numerator * 10 + Int64(bytes[index] - 0x30)
                    divisor *= 10
                }
                index += 1
            }
            guard index > fractionStart else {
                return nil
            }
            fractionalSeconds = Double(numerator) / Double(divisor)
        }

        let targetTimeZone: TimeZone
        if index == bytes.count {
            // Component-based resolution keeps local timestamps inside DST spring-forward
            // gaps valid instead of returning nil like DateFormatter does.
            targetTimeZone = timeZone
        } else {
            if bytes[index] == 0x20 {
                index += 1
            }
            guard let explicitTimeZone = parseTimeZoneSuffix(bytes[index...]) else {
                return nil
            }
            targetTimeZone = explicitTimeZone
        }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = targetTimeZone
        let components = DateComponents(
            timeZone: targetTimeZone,
            year: year,
            month: month,
            day: day,
            hour: hour,
            minute: minute,
            second: second
        )
        guard let baseDate = calendar.date(from: components) else {
            return nil
        }
        return fractionalSeconds == 0 ? baseDate : baseDate.addingTimeInterval(fractionalSeconds)
    }

    private func isValidDateSeparator(_ first: UInt8, _ second: UInt8) -> Bool {
        switch style {
        case .exif:
            return first == 0x3A && second == 0x3A
        case .video:
            return first == second && (first == 0x2D || first == 0x3A)
        }
    }

    private func isValidDateTimeSeparator(_ byte: UInt8) -> Bool {
        switch style {
        case .exif:
            return byte == 0x20
        case .video:
            return byte == 0x20 || byte == 0x54 || byte == 0x74
        }
    }

    private func parseTimeZoneSuffix(_ suffix: ArraySlice<UInt8>) -> TimeZone? {
        guard let first = suffix.first else {
            return nil
        }
        if suffix.count == 1, first == 0x5A || first == 0x7A {
            return TimeZone(secondsFromGMT: 0)
        }
        guard first == 0x2B || first == 0x2D else {
            return nil
        }
        let sign = first == 0x2B ? 1 : -1
        let rest = suffix.dropFirst()
        let start = rest.startIndex

        let offsetHour: Int?
        let offsetMinute: Int?
        switch rest.count {
        case 5:
            guard rest[start + 2] == 0x3A else {
                return nil
            }
            offsetHour = parseASCIIInt(rest[start..<(start + 2)])
            offsetMinute = parseASCIIInt(rest[(start + 3)..<(start + 5)])
        case 4:
            offsetHour = parseASCIIInt(rest[start..<(start + 2)])
            offsetMinute = parseASCIIInt(rest[(start + 2)..<(start + 4)])
        case 2:
            offsetHour = parseASCIIInt(rest[start..<(start + 2)])
            offsetMinute = 0
        default:
            return nil
        }

        guard let hour = offsetHour,
              let minute = offsetMinute,
              (0...23).contains(hour),
              (0...59).contains(minute) else {
            return nil
        }
        let totalSeconds = sign * (hour * 3600 + minute * 60)
        return TimeZone(secondsFromGMT: totalSeconds)
    }

    private func parseASCIIInt(_ slice: ArraySlice<UInt8>) -> Int? {
        var result = 0
        for byte in slice {
            guard byte >= 0x30, byte <= 0x39 else {
                return nil
            }
            result = result * 10 + Int(byte - 0x30)
        }
        return result
    }

    private func isValidCalendarDay(year: Int, month: Int, day: Int) -> Bool {
        var calendar = Calendar(identifier: .gregorian)
        guard let gmt = TimeZone(secondsFromGMT: 0) else {
            return false
        }
        calendar.timeZone = gmt
        let monthStartComponents = DateComponents(year: year, month: month, day: 1, hour: 12)
        guard let firstOfMonth = calendar.date(from: monthStartComponents),
              let validDayRange = calendar.range(of: .day, in: .month, for: firstOfMonth) else {
            return false
        }
        return validDayRange.contains(day)
    }
}
