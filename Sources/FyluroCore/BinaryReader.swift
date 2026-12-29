import Foundation

enum BinaryByteOrder: Sendable {
    case littleEndian
    case bigEndian
}

typealias ExifByteOrder = BinaryByteOrder

enum BinaryReader: Sendable {
    /// Data slices keep their parent's indices; rebase so absolute offsets
    /// starting at 0 are always valid.
    static func rebased(_ data: Data) -> Data {
        data.startIndex == 0 ? data : Data(data)
    }

    static func readUInt16(_ data: Data, at offset: Int, order: BinaryByteOrder) -> UInt16? {
        guard offset >= 0 else {
            return nil
        }
        let (base, overflowed) = data.startIndex.addingReportingOverflow(offset)
        guard !overflowed, base <= data.endIndex, data.endIndex - base >= 2 else {
            return nil
        }
        let b0 = UInt16(data[base])
        let b1 = UInt16(data[base + 1])
        switch order {
        case .bigEndian:
            return (b0 << 8) | b1
        case .littleEndian:
            return (b1 << 8) | b0
        }
    }

    static func readUInt16BE(_ data: Data, at offset: Int) -> UInt16? {
        readUInt16(data, at: offset, order: .bigEndian)
    }

    static func readUInt16LE(_ data: Data, at offset: Int) -> UInt16? {
        readUInt16(data, at: offset, order: .littleEndian)
    }

    static func readUInt32(_ data: Data, at offset: Int, order: BinaryByteOrder) -> UInt32? {
        guard offset >= 0 else {
            return nil
        }
        let (base, overflowed) = data.startIndex.addingReportingOverflow(offset)
        guard !overflowed, base <= data.endIndex, data.endIndex - base >= 4 else {
            return nil
        }
        var value: UInt32 = 0
        switch order {
        case .bigEndian:
            for index in 0..<4 {
                value = (value << 8) | UInt32(data[base + index])
            }
        case .littleEndian:
            for index in (0..<4).reversed() {
                value = (value << 8) | UInt32(data[base + index])
            }
        }
        return value
    }

    static func readUInt32BE(_ data: Data, at offset: Int) -> UInt32? {
        readUInt32(data, at: offset, order: .bigEndian)
    }

    static func readUInt64BE(_ data: Data, at offset: Int) -> UInt64? {
        guard offset >= 0 else {
            return nil
        }
        let (base, overflowed) = data.startIndex.addingReportingOverflow(offset)
        guard !overflowed, base <= data.endIndex, data.endIndex - base >= 8 else {
            return nil
        }
        var value: UInt64 = 0
        for index in 0..<8 {
            value = (value << 8) | UInt64(data[base + index])
        }
        return value
    }
}

enum BinaryStringDecoder: Sendable {
    static func nulTerminatedUTF8(_ data: Data) -> String? {
        let terminatorIndex = data.firstIndex(of: 0) ?? data.endIndex
        let trimmed = String(decoding: data[data.startIndex..<terminatorIndex], as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func nulTerminatedUTF8(_ data: Data, at offset: Int, length: Int) -> String? {
        guard offset >= 0, length > 0 else {
            return nil
        }
        let (base, overflowed) = data.startIndex.addingReportingOverflow(offset)
        guard !overflowed, base <= data.endIndex, data.endIndex - base >= length else {
            return nil
        }
        return nulTerminatedUTF8(data[base..<(base + length)])
    }

    static func printableASCII(in data: Data, from offset: Int, maxLength: Int) -> String? {
        guard offset >= 0, maxLength > 0 else {
            return nil
        }
        let (base, overflowed) = data.startIndex.addingReportingOverflow(offset)
        guard !overflowed, base < data.endIndex else {
            return nil
        }
        let end = base + min(maxLength, data.endIndex - base)
        var run: [UInt8] = []
        for index in base..<end {
            let byte = data[index]
            guard byte >= 0x20, byte <= 0x7E else {
                break
            }
            run.append(byte)
        }
        let trimmed = String(decoding: run, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
