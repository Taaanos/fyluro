import Foundation

public enum ReceiptTestHelpers {
    public enum ReceiptReadError: LocalizedError {
        case invalidJSONObject(line: String)

        public var errorDescription: String? {
            switch self {
            case let .invalidJSONObject(line):
                return "Receipt line is not a JSON dictionary: \(line)"
            }
        }
    }

    public static func readReceiptEvents(at url: URL) throws -> [[String: Any]] {
        let data = try Data(contentsOf: url)
        let lines = String(decoding: data, as: UTF8.self)
            .split(separator: "\n", omittingEmptySubsequences: true)
        return try lines.map { rawLine in
            let line = String(rawLine)
            let object = try JSONSerialization.jsonObject(with: Data(line.utf8))
            guard let dictionary = object as? [String: Any] else {
                throw ReceiptReadError.invalidJSONObject(line: line)
            }
            return dictionary
        }
    }

    public static func readReceiptEvents(atPath path: String) throws -> [[String: Any]] {
        try readReceiptEvents(at: URL(fileURLWithPath: path))
    }

    public static func readReceiptEventsLenient(atPath path: String) throws -> [[String: Any]] {
        let text = try String(contentsOfFile: path, encoding: .utf8)
        var events: [[String: Any]] = []
        for line in text.split(separator: "\n") {
            guard let data = line.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                continue
            }
            events.append(json)
        }
        return events
    }
}
