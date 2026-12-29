import Foundation
@testable import FyluroCore

enum BinaryFixtureBuilders {
    static func u16BE(_ value: UInt16) -> [UInt8] {
        [UInt8(value >> 8), UInt8(value & 0xFF)]
    }

    static func u16LE(_ value: UInt16) -> [UInt8] {
        [UInt8(value & 0xFF), UInt8(value >> 8)]
    }

    static func u16(_ value: UInt16, _ order: ExifByteOrder) -> [UInt8] {
        order == .bigEndian ? u16BE(value) : u16LE(value)
    }

    static func u32BE(_ value: UInt32) -> [UInt8] {
        [
            UInt8(value >> 24),
            UInt8((value >> 16) & 0xFF),
            UInt8((value >> 8) & 0xFF),
            UInt8(value & 0xFF),
        ]
    }

    static func u32LE(_ value: UInt32) -> [UInt8] {
        [
            UInt8(value & 0xFF),
            UInt8((value >> 8) & 0xFF),
            UInt8((value >> 16) & 0xFF),
            UInt8(value >> 24),
        ]
    }

    static func u32(_ value: UInt32, _ order: ExifByteOrder) -> [UInt8] {
        order == .bigEndian ? u32BE(value) : u32LE(value)
    }

    static func appendU16BE(_ value: UInt16, to data: inout Data) {
        data.append(contentsOf: u16BE(value))
    }

    static func appendU16LE(_ value: UInt16, to data: inout Data) {
        data.append(contentsOf: u16LE(value))
    }

    static func appendU32BE(_ value: UInt32, to data: inout Data) {
        data.append(contentsOf: u32BE(value))
    }

    static func appendU32LE(_ value: UInt32, to data: inout Data) {
        data.append(contentsOf: u32LE(value))
    }

    /// Encodes fourCC as raw low bytes per scalar (e.g. 0xA9 for `©`) rather than `.ascii`
    /// so non-ASCII QuickTime tags like `©mak` never crash with a nil force-unwrap.
    static func box(_ type: String, payload: Data = Data()) -> Data {
        box(size: UInt32(8 + payload.count), type: type, payload: payload)
    }

    static func box(size: UInt32, type: String, payload: Data = Data()) -> Data {
        var data = Data()
        data.append(contentsOf: u32BE(size))
        data.append(Data(type.unicodeScalars.map { UInt8($0.value & 0xFF) }))
        data.append(payload)
        return data
    }

    struct TIFFEntry {
        let tag: UInt16
        let type: UInt16
        let count: UInt32
        let value: [UInt8]

        init(tag: UInt16, type: UInt16 = 2, count: UInt32, value: [UInt8]) {
            self.tag = tag
            self.type = type
            self.count = count
            self.value = value
        }
    }

    static func tiff(entries: [TIFFEntry], order: ExifByteOrder, tail: [UInt8] = []) -> [UInt8] {
        var bytes: [UInt8] = order == .bigEndian ? [0x4D, 0x4D] : [0x49, 0x49]
        bytes += u16(0x2A, order) + u32(8, order)
        bytes += u16(UInt16(entries.count), order)
        for entry in entries {
            bytes += u16(entry.tag, order) + u16(entry.type, order) + u32(entry.count, order) + entry.value
        }
        bytes += u32(0, order)
        bytes += tail
        return bytes
    }

    static func seiContinuationEncode(_ value: Int) -> [UInt8] {
        var remaining = value
        var bytes: [UInt8] = []
        while remaining >= 0xFF {
            bytes.append(0xFF)
            remaining -= 0xFF
        }
        bytes.append(UInt8(remaining))
        return bytes
    }

    static func seiTypeSizePayload(type: Int, payload: [UInt8]) -> [UInt8] {
        seiContinuationEncode(type) + seiContinuationEncode(payload.count) + payload
    }
}
