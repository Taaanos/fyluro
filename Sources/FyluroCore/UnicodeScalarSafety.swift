import Foundation

public enum UnicodeScalarSafety: Sendable {
    public static func isControlOrBidiScalar(_ scalar: UnicodeScalar) -> Bool {
        switch scalar.value {
        case 0x0000...0x001F: // C0 controls (ESC, CR, LF, TAB, BEL, BS, etc.)
            return true
        case 0x007F...0x009F: // DEL and C1 controls (including 8-bit CSI 0x9B, OSC 0x9D)
            return true
        case 0x061C,          // ARABIC LETTER MARK
             0x200E...0x200F, // LRM, RLM
             0x2028...0x2029, // LINE SEPARATOR, PARAGRAPH SEPARATOR
             0x202A...0x202E, // LRE, RLE, PDF, LRO, RLO (U+202E)
             0x2066...0x2069: // LRI, RLI, FSI, PDI
            return true
        default:
            return false
        }
    }
}
