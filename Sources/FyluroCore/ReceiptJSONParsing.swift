import Foundation

enum ReceiptJSONParsing: Sendable {
    struct SessionStartedEnvelope {
        let sessionID: String
        let startedAt: Date
        let data: [String: Any]
    }

    enum SessionStartedEnvelopeResult {
        case parsed(SessionStartedEnvelope)
        case unreadable(reason: String)
    }

    static func trimTrailingLineEndings(_ data: Data) -> Data {
        var endIndex = data.endIndex
        while endIndex > data.startIndex {
            let previousIndex = data.index(before: endIndex)
            let byte = data[previousIndex]
            if byte == 0x0A || byte == 0x0D {
                endIndex = previousIndex
            } else {
                break
            }
        }
        return data[data.startIndex..<endIndex]
    }

    static func strictBool(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber else {
            return nil
        }
        guard CFGetTypeID(number) == CFBooleanGetTypeID() else {
            return nil
        }
        return number.boolValue
    }

    static func nonEmptyString(_ value: Any?) -> String? {
        guard let string = value as? String else {
            return nil
        }
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : string
    }

    static func parseSessionStartedEnvelope(_ lineData: Data) -> SessionStartedEnvelopeResult {
        let trimmed = trimTrailingLineEndings(lineData)
        guard !trimmed.isEmpty else {
            return .unreadable(reason: "empty receipt header")
        }

        guard let object = try? JSONSerialization.jsonObject(with: trimmed),
              let dictionary = object as? [String: Any] else {
            return .unreadable(reason: "invalid JSON in receipt header")
        }

        guard let eventType = dictionary["event_type"] as? String,
              eventType == "SESSION_STARTED" else {
            return .unreadable(reason: "first receipt event is not SESSION_STARTED")
        }

        guard let sessionID = nonEmptyString(dictionary["session_id"]) else {
            return .unreadable(reason: "missing session_id in SESSION_STARTED")
        }

        guard let timestampString = dictionary["timestamp"] as? String,
              let startedAt = ISO8601TimestampParser.parse(timestampString) else {
            return .unreadable(reason: "missing or invalid timestamp in SESSION_STARTED")
        }

        guard let data = dictionary["data"] as? [String: Any] else {
            return .unreadable(reason: "missing data object in SESSION_STARTED")
        }

        return .parsed(SessionStartedEnvelope(
            sessionID: sessionID,
            startedAt: startedAt,
            data: data
        ))
    }
}
