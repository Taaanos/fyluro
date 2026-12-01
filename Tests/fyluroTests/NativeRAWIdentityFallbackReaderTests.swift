import Foundation
import XCTest
@testable import FyluroCore

final class NativeRAWIdentityFallbackReaderTests: XCTestCase {
    private var tempDirectory: URL!
    private let reader = NativeRAWIdentityFallbackReader()

    override func setUpWithError() throws {
        tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("native-raw-fallback-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDirectory {
            try? FileManager.default.removeItem(at: tempDirectory)
        }
    }

    func testGenericTIFFPathHandlesStandardMagicRegardlessOfExtension() throws {
        let tiff = minimalTIFF(make: "NIKON CORPORATION", model: "NIKON D850", magic: 0x2A, order: .bigEndian)
        let fileURL = try writeFile(Data(tiff), name: "sample.nef")

        let decoded = reader.identity(for: fileURL)

        XCTAssertEqual(decoded?.make, "NIKON CORPORATION")
        XCTAssertEqual(decoded?.model, "NIKON D850")
    }

    func testGenericTIFFPathHandlesRW2MagicVariant() throws {
        let tiff = minimalTIFF(make: nil, model: "DMC-GH6", magic: 0x55, order: .littleEndian)
        let fileURL = try writeFile(Data(tiff), name: "sample.rw2")

        XCTAssertEqual(reader.identity(for: fileURL)?.model, "DMC-GH6")
    }

    func testCR3ExtensionDispatchesToCanonUuidPathNotGenericTIFF() throws {
        let tiffURL = try writeFile(
            Data(minimalTIFF(make: "Canon", model: "EOS R5", magic: 0x2A, order: .bigEndian)),
            name: "tiff-disguised.cr3"
        )
        XCTAssertNil(reader.identity(for: tiffURL))

        let cr3URL = try writeFile(minimalCR3(make: "Canon", model: "EOS M50"), name: "sample.cr3")
        let decoded = reader.identity(for: cr3URL)
        XCTAssertEqual(decoded?.make, "Canon")
        XCTAssertEqual(decoded?.model, "EOS M50")
    }

    func testRAFExtensionDispatchesToFujiFilmPathNotGenericTIFF() throws {
        let tiffURL = try writeFile(
            Data(minimalTIFF(make: "FUJIFILM", model: "X-T5", magic: 0x2A, order: .bigEndian)),
            name: "tiff-disguised.raf"
        )
        XCTAssertNil(reader.identity(for: tiffURL))

        let rafURL = try writeFile(minimalRAF(make: "FUJIFILM", model: "FinePix S5Pro"), name: "sample.raf")
        let decoded = reader.identity(for: rafURL)
        XCTAssertEqual(decoded?.make, "FUJIFILM")
        XCTAssertEqual(decoded?.model, "FinePix S5Pro")
    }

    func testMRWExtensionDispatchesToMinoltaPathNotGenericTIFF() throws {
        let tiffURL = try writeFile(
            Data(minimalTIFF(make: "Minolta", model: "DiMAGE A2", magic: 0x2A, order: .bigEndian)),
            name: "tiff-disguised.mrw"
        )
        XCTAssertNil(reader.identity(for: tiffURL))

        let mrwURL = try writeFile(minimalMRW(make: "Konica Minolta Camera, Inc.", model: "DiMAGE A2"), name: "sample.mrw")
        let decoded = reader.identity(for: mrwURL)
        XCTAssertEqual(decoded?.make, "Konica Minolta Camera, Inc.")
        XCTAssertEqual(decoded?.model, "DiMAGE A2")
    }

    func testReturnsNilForGarbageWithGenericExtension() throws {
        let fileURL = try writeFile(Data("just some random bytes, not TIFF at all".utf8), name: "sample.arw")

        XCTAssertNil(reader.identity(for: fileURL))
    }

    func testExtensionMatchingIsCaseInsensitive() throws {
        let cr3URL = try writeFile(minimalCR3(make: "Canon", model: "EOS M50"), name: "SAMPLE.CR3")
        let cr3 = reader.identity(for: cr3URL)
        XCTAssertEqual(cr3?.make, "Canon")
        XCTAssertEqual(cr3?.model, "EOS M50")

        let rafURL = try writeFile(minimalRAF(make: "FUJIFILM", model: "FinePix S5Pro"), name: "SAMPLE.RAF")
        let raf = reader.identity(for: rafURL)
        XCTAssertEqual(raf?.make, "FUJIFILM")
        XCTAssertEqual(raf?.model, "FinePix S5Pro")

        let mrwURL = try writeFile(minimalMRW(make: "Konica Minolta Camera, Inc.", model: "DiMAGE A2"), name: "SAMPLE.MRW")
        let mrw = reader.identity(for: mrwURL)
        XCTAssertEqual(mrw?.make, "Konica Minolta Camera, Inc.")
        XCTAssertEqual(mrw?.model, "DiMAGE A2")
    }

    private func u32(_ value: UInt32, _ order: ExifByteOrder) -> [UInt8] {
        let bytes = [UInt8(value >> 24), UInt8((value >> 16) & 0xFF), UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF)]
        return order == .bigEndian ? bytes : bytes.reversed()
    }

    private func u16(_ value: UInt16, _ order: ExifByteOrder) -> [UInt8] {
        order == .bigEndian ? [UInt8(value >> 8), UInt8(value & 0xFF)] : [UInt8(value & 0xFF), UInt8(value >> 8)]
    }

    private func minimalTIFF(make: String?, model: String?, magic: UInt16, order: ExifByteOrder) -> [UInt8] {
        var entries: [(tag: UInt16, value: [UInt8])] = []
        var tail: [UInt8] = []
        let entryCount = (make != nil ? 1 : 0) + (model != nil ? 1 : 0)
        var tailOffset = 8 + 2 + 12 * entryCount + 4

        if let make {
            let bytes = Array(make.utf8) + [0x00]
            entries.append((0x010F, u16(0x010F, order) + u16(2, order) + u32(UInt32(bytes.count), order)
                + u32(UInt32(tailOffset), order)))
            tail += bytes
            tailOffset += bytes.count
        }
        if let model {
            let bytes = Array(model.utf8) + [0x00]
            entries.append((0x0110, u16(0x0110, order) + u16(2, order) + u32(UInt32(bytes.count), order)
                + u32(UInt32(tailOffset), order)))
            tail += bytes
        }

        var bytes: [UInt8] = order == .bigEndian ? [0x4D, 0x4D] : [0x49, 0x49]
        bytes += u16(magic, order) + u32(8, order)
        bytes += u16(UInt16(entries.count), order)
        for entry in entries { bytes += entry.value }
        bytes += u32(0, order)
        bytes += tail
        return bytes
    }

    private func box(_ type: String, payload: Data) -> Data {
        var data = Data()
        data.append(contentsOf: u32(UInt32(8 + payload.count), .bigEndian))
        data.append(Data(type.unicodeScalars.map { UInt8($0.value & 0xFF) }))
        data.append(payload)
        return data
    }

    private func minimalCR3(make: String, model: String) -> Data {
        let tiff = minimalTIFF(make: make, model: model, magic: 0x2A, order: .bigEndian)
        let cmt1 = box("CMT1", payload: Data(tiff))
        let uuid = box("uuid", payload: CanonVideoMetadata.movieUuidUsertype + cmt1)
        let moov = box("moov", payload: uuid)
        let ftyp = box("ftyp", payload: Data("crx \0\0\0\0".utf8))
        return ftyp + moov
    }

    private func minimalRAF(make: String, model: String) -> Data {
        let tiff = minimalTIFF(make: make, model: model, magic: 0x2A, order: .littleEndian)
        let exifPayload = Array("Exif\0\0".utf8) + tiff
        let app1 = [UInt8(0xFF), 0xE1] + u16(UInt16(exifPayload.count + 2), .bigEndian) + exifPayload
        let jpeg = [UInt8(0xFF), 0xD8] + app1 + [0xFF, 0xD9]

        var header = Data("FUJIFILM".utf8)
        header.append(Data(repeating: 0, count: 0x70 - header.count))
        header.replaceSubrange(0x54..<0x58, with: u32(0x70, .bigEndian))
        header.replaceSubrange(0x58..<0x5C, with: u32(UInt32(jpeg.count), .bigEndian))
        return header + Data(jpeg)
    }

    private func minimalMRW(make: String, model: String) -> Data {
        let tiff = minimalTIFF(make: make, model: model, magic: 0x2A, order: .bigEndian)
        var ttw = Data("\0TTW".utf8)
        ttw.append(contentsOf: u32(UInt32(tiff.count), .bigEndian))
        ttw.append(contentsOf: tiff)

        var header = Data("\0MRM".utf8)
        header.append(contentsOf: u32(UInt32(ttw.count), .bigEndian))
        return header + ttw
    }

    private func writeFile(_ data: Data, name: String) throws -> URL {
        let url = tempDirectory.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }
}
