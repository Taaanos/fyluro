import Foundation

public enum TerminalTextSanitizer {
    public static func sanitize(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: UnicodeScalarSafety.isControlOrBidiScalar) else {
            return text
        }

        var result = ""
        result.reserveCapacity(text.unicodeScalars.count)

        for scalar in text.unicodeScalars {
            if UnicodeScalarSafety.isControlOrBidiScalar(scalar) {
                let hex = String(scalar.value, radix: 16, uppercase: true)
                let padded = hex.count < 4
                    ? String(repeating: "0", count: 4 - hex.count) + hex
                    : hex
                result += "\\u{\(padded)}"
            } else {
                result.unicodeScalars.append(scalar)
            }
        }

        return result
    }
}
