import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum SyntheticMediaFixtures {
    public static func writeTinyImage(
        to fileURL: URL,
        utType: UTType,
        tiffMake: String? = nil,
        tiffModel: String? = nil,
        tiffDateTime: String? = nil,
        dateTimeOriginal: String? = "2025:03:09 13:13:11",
        exifBodySerial: String? = nil,
        seedByte: UInt8? = nil
    ) throws {
        let image = try makeTinyCGImage(seedByte: seedByte)

        var tiffDictionary: [String: Any] = [:]
        if let tiffMake {
            tiffDictionary[kCGImagePropertyTIFFMake as String] = tiffMake
        }
        if let tiffModel {
            tiffDictionary[kCGImagePropertyTIFFModel as String] = tiffModel
        }
        if let tiffDateTime {
            tiffDictionary[kCGImagePropertyTIFFDateTime as String] = tiffDateTime
        }

        var exifDictionary: [String: Any] = [:]
        if utType == .jpeg, let dateTimeOriginal {
            exifDictionary[kCGImagePropertyExifDateTimeOriginal as String] = dateTimeOriginal
        }
        if let exifBodySerial {
            exifDictionary[kCGImagePropertyExifBodySerialNumber as String] = exifBodySerial
        }

        var properties: [String: Any] = [:]
        if !exifDictionary.isEmpty {
            properties[kCGImagePropertyExifDictionary as String] = exifDictionary
        }
        if !tiffDictionary.isEmpty {
            properties[kCGImagePropertyTIFFDictionary as String] = tiffDictionary
        }

        guard let destination = CGImageDestinationCreateWithURL(
            fileURL as CFURL,
            utType.identifier as CFString,
            1,
            nil
        ) else {
            throw NSError(domain: "SyntheticMediaFixtures", code: 3)
        }

        CGImageDestinationAddImage(destination, image, properties.isEmpty ? nil : properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw NSError(domain: "SyntheticMediaFixtures", code: 4)
        }
    }

    public static func writeTinyJPEG(
        to fileURL: URL,
        tiffMake: String? = "Canon",
        tiffModel: String? = "EOS 5D Mark IV",
        tiffDateTime: String? = nil,
        dateTimeOriginal: String? = "2026:07:14 10:00:00",
        exifBodySerial: String? = nil,
        seedByte: UInt8? = nil
    ) throws {
        try writeTinyImage(
            to: fileURL,
            utType: .jpeg,
            tiffMake: tiffMake,
            tiffModel: tiffModel,
            tiffDateTime: tiffDateTime,
            dateTimeOriginal: dateTimeOriginal,
            exifBodySerial: exifBodySerial,
            seedByte: seedByte
        )
    }

    public static func writeTinyPNG(to fileURL: URL, seedByte: UInt8) throws {
        try writeTinyImage(
            to: fileURL,
            utType: .png,
            dateTimeOriginal: nil,
            seedByte: seedByte
        )
    }

    private static func makeTinyCGImage(seedByte: UInt8?) throws -> CGImage {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        if let seedByte {
            var pixels: [UInt8] = [
                seedByte, seedByte ^ 0x55, seedByte ^ 0xAA, 255,
                seedByte ^ 0x11, seedByte, 128, 255,
                64, seedByte ^ 0x33, seedByte, 255,
                255, 128, seedByte, 255,
            ]
            let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
            guard let context = CGContext(
                data: &pixels,
                width: 2,
                height: 2,
                bitsPerComponent: 8,
                bytesPerRow: 8,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            ) else {
                throw NSError(domain: "SyntheticMediaFixtures", code: 1)
            }
            guard let image = context.makeImage() else {
                throw NSError(domain: "SyntheticMediaFixtures", code: 2)
            }
            return image
        }

        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        guard let context = CGContext(
            data: nil,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            throw NSError(domain: "SyntheticMediaFixtures", code: 1)
        }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard let image = context.makeImage() else {
            throw NSError(domain: "SyntheticMediaFixtures", code: 2)
        }
        return image
    }

    public static func writeMinimalCR2(
        to fileURL: URL,
        make: String,
        model: String,
        dateTimeOriginal: String
    ) throws {
        func appendU16LE(_ value: UInt16, to data: inout Data) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        func appendU32LE(_ value: UInt32, to data: inout Data) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        func appendInlineASCII(_ bytes: Data, tag: UInt16, to data: inout Data) {
            appendU16LE(tag, to: &data)
            appendU16LE(2, to: &data)
            appendU32LE(UInt32(bytes.count), to: &data)
            data.append(bytes)
            if bytes.count < 4 {
                data.append(Data(repeating: 0, count: 4 - bytes.count))
            }
        }
        func appendOffsetEntry(tag: UInt16, type: UInt16, count: UInt32, valueOrOffset: UInt32, to data: inout Data) {
            appendU16LE(tag, to: &data)
            appendU16LE(type, to: &data)
            appendU32LE(count, to: &data)
            appendU32LE(valueOrOffset, to: &data)
        }

        let makeBytes = Data(make.utf8) + Data([0])
        let modelBytes = Data(model.utf8) + Data([0])
        let dtoBytes = Data(dateTimeOriginal.utf8) + Data([0])

        let ifd0Offset: UInt32 = 16
        let entryCount: UInt16 = 11
        var cursor = Int(ifd0Offset) + 2 + Int(entryCount) * 12 + 4
        let pixelOffset = UInt32(cursor)
        cursor += 2

        var makeOffset: UInt32 = 0
        if makeBytes.count > 4 {
            makeOffset = UInt32(cursor)
            cursor += makeBytes.count + (makeBytes.count % 2)
        }
        var modelOffset: UInt32 = 0
        if modelBytes.count > 4 {
            modelOffset = UInt32(cursor)
            cursor += modelBytes.count + (modelBytes.count % 2)
        }

        let exifIFDOffset = UInt32(cursor)
        cursor += 2 + 12 + 4
        let dtoOffset = UInt32(cursor)

        var out = Data("II".utf8)
        appendU16LE(0x002A, to: &out)
        appendU32LE(ifd0Offset, to: &out)
        out.append(contentsOf: [0x43, 0x52, 0x02, 0x00]) // CR\x02\x00
        appendU32LE(ifd0Offset, to: &out)

        appendU16LE(entryCount, to: &out)
        appendOffsetEntry(tag: 0x0100, type: 4, count: 1, valueOrOffset: 1, to: &out)
        appendOffsetEntry(tag: 0x0101, type: 4, count: 1, valueOrOffset: 1, to: &out)
        appendOffsetEntry(tag: 0x0102, type: 3, count: 1, valueOrOffset: 8, to: &out)
        appendOffsetEntry(tag: 0x0103, type: 3, count: 1, valueOrOffset: 1, to: &out)
        appendOffsetEntry(tag: 0x0106, type: 3, count: 1, valueOrOffset: 1, to: &out)
        if makeBytes.count <= 4 {
            appendInlineASCII(makeBytes, tag: 0x010F, to: &out)
        } else {
            appendOffsetEntry(tag: 0x010F, type: 2, count: UInt32(makeBytes.count), valueOrOffset: makeOffset, to: &out)
        }
        if modelBytes.count <= 4 {
            appendInlineASCII(modelBytes, tag: 0x0110, to: &out)
        } else {
            appendOffsetEntry(tag: 0x0110, type: 2, count: UInt32(modelBytes.count), valueOrOffset: modelOffset, to: &out)
        }
        appendOffsetEntry(tag: 0x0111, type: 4, count: 1, valueOrOffset: pixelOffset, to: &out)
        appendOffsetEntry(tag: 0x0115, type: 3, count: 1, valueOrOffset: 1, to: &out)
        appendOffsetEntry(tag: 0x0117, type: 4, count: 1, valueOrOffset: 1, to: &out)
        appendOffsetEntry(tag: 0x8769, type: 4, count: 1, valueOrOffset: exifIFDOffset, to: &out)
        appendU32LE(0, to: &out)

        out.append(contentsOf: [0x80, 0x00])
        if makeBytes.count > 4 {
            out.append(makeBytes)
            if makeBytes.count % 2 == 1 { out.append(0) }
        }
        if modelBytes.count > 4 {
            out.append(modelBytes)
            if modelBytes.count % 2 == 1 { out.append(0) }
        }

        appendU16LE(1, to: &out)
        if dtoBytes.count <= 4 {
            appendInlineASCII(dtoBytes, tag: 0x9003, to: &out)
        } else {
            appendOffsetEntry(tag: 0x9003, type: 2, count: UInt32(dtoBytes.count), valueOrOffset: dtoOffset, to: &out)
        }
        appendU32LE(0, to: &out)
        if dtoBytes.count > 4 {
            out.append(dtoBytes)
        }

        try out.write(to: fileURL)
    }
}
