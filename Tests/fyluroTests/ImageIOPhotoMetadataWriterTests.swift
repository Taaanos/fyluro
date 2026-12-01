import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import FyluroCore

final class ImageIOPhotoMetadataWriterTests: RuntimeFixtureTestCase {
    func testWriteRoundTripsMakeModelDateFilmStockAndISO() throws {
        let photoURL = tempRoot.appendingPathComponent("roll/photo.jpg", isDirectory: false)
        try FileManager.default.createDirectory(
            at: photoURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try writeTinyImage(to: photoURL, utType: .jpeg, tiffMake: "Canon", tiffModel: "EOS 5D Mark IV")

        let override = FilmModeOverride(
            year: 1998,
            month: 7,
            camera: "Pentax K1000",
            lens: "50mm f/1.8",
            filmStock: "Kodak Gold 200",
            iso: 200,
            shotAtISO: 800,
            developmentNotes: "HC-110 dilution B, 9 min, pulled 1 stop",
            scannerSetup: "Epson V600 + VueScan",
            creator: "Jane Doe",
            copyright: "© 1998 Jane Doe"
        )
        try ImageIOPhotoMetadataWriter().write(override: override, to: photoURL)

        let metadata = ImageIOPhotoMetadataExtractor().extract(from: photoURL)
        XCTAssertNil(metadata.cameraMake)
        XCTAssertEqual(metadata.cameraModel, "Pentax K1000")
        XCTAssertEqual(metadata.captureDateSource, .dateTimeOriginal)

        // EXIF DateTimeOriginal carries no timezone; ImageIOPhotoMetadataExtractor's
        // ExifDateParser assumes local wall-clock time when parsing it back, so
        // decode using the same convention here rather than UTC.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let components = calendar.dateComponents(
            [.year, .month, .day],
            from: try XCTUnwrap(metadata.captureDateTime)
        )
        XCTAssertEqual(components.year, 1998)
        XCTAssertEqual(components.month, 7)
        XCTAssertEqual(components.day, 1)

        guard let imageSource = CGImageSourceCreateWithURL(photoURL as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(imageSource, 0, nil) as? [String: Any],
              let exif = properties[kCGImagePropertyExifDictionary as String] as? [String: Any],
              let tiff = properties[kCGImagePropertyTIFFDictionary as String] as? [String: Any]
        else {
            XCTFail("Expected EXIF and TIFF dictionaries to be present after writing")
            return
        }
        XCTAssertEqual(exif[kCGImagePropertyExifUserComment as String] as? String, "Kodak Gold 200")
        XCTAssertEqual(exif[kCGImagePropertyExifISOSpeedRatings as String] as? [Int], [200])
        XCTAssertEqual(exif[kCGImagePropertyExifLensModel as String] as? String, "50mm f/1.8")
        XCTAssertEqual(exif[kCGImagePropertyExifExposureIndex as String] as? Double, 800.0)
        XCTAssertEqual(tiff[kCGImagePropertyTIFFImageDescription as String] as? String, "HC-110 dilution B, 9 min, pulled 1 stop")
        XCTAssertEqual(tiff[kCGImagePropertyTIFFSoftware as String] as? String, "Epson V600 + VueScan")
        XCTAssertEqual(tiff[kCGImagePropertyTIFFArtist as String] as? String, "Jane Doe")
        XCTAssertEqual(tiff[kCGImagePropertyTIFFCopyright as String] as? String, "© 1998 Jane Doe")
    }

    func testWriteOmitsOptionalFieldsWhenNotProvided() throws {
        let photoURL = tempRoot.appendingPathComponent("roll/photo-no-extras.jpg", isDirectory: false)
        try FileManager.default.createDirectory(
            at: photoURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try writeTinyImage(to: photoURL, utType: .jpeg, tiffMake: "Canon", tiffModel: "EOS 5D Mark IV")

        let override = FilmModeOverride(year: 2005, month: 11, camera: "Contax T2", filmStock: nil, iso: nil, creator: nil, copyright: nil)
        try ImageIOPhotoMetadataWriter().write(override: override, to: photoURL)

        let metadata = ImageIOPhotoMetadataExtractor().extract(from: photoURL)
        XCTAssertEqual(metadata.cameraModel, "Contax T2")

        guard let imageSource = CGImageSourceCreateWithURL(photoURL as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(imageSource, 0, nil) as? [String: Any]
        else {
            XCTFail("Expected properties to be present after writing")
            return
        }
        let tiff = properties[kCGImagePropertyTIFFDictionary as String] as? [String: Any]
        let exif = properties[kCGImagePropertyExifDictionary as String] as? [String: Any]
        XCTAssertNil(tiff?[kCGImagePropertyTIFFArtist as String])
        XCTAssertNil(tiff?[kCGImagePropertyTIFFCopyright as String])
        XCTAssertNil(exif?[kCGImagePropertyExifLensModel as String])
        XCTAssertNil(exif?[kCGImagePropertyExifExposureIndex as String])
        XCTAssertNil(tiff?[kCGImagePropertyTIFFImageDescription as String])
        XCTAssertNil(tiff?[kCGImagePropertyTIFFSoftware as String])
    }

    func testWriteThrowsForUnsupportedImageTypeAndLeavesFileUntouched() throws {
        let fileURL = tempRoot.appendingPathComponent("roll/photo.gif", isDirectory: false)
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try writeTinyImage(to: fileURL, utType: .gif, tiffMake: nil, tiffModel: nil)
        let originalData = try Data(contentsOf: fileURL)

        let override = FilmModeOverride(year: 2000, month: 1, camera: "Test Camera", filmStock: nil, iso: nil, creator: nil, copyright: nil)
        XCTAssertThrowsError(try ImageIOPhotoMetadataWriter().write(override: override, to: fileURL)) { error in
            guard case ImageIOPhotoMetadataWriterError.unsupportedImageType = error else {
                XCTFail("Expected unsupportedImageType, got \(error)")
                return
            }
        }

        let afterData = try Data(contentsOf: fileURL)
        XCTAssertEqual(originalData, afterData)
    }

    func testWriteThrowsUnsupportedImageTypeForRealRAWFixtureAndLeavesFileUntouched() throws {
        let photoURL = tempRoot.appendingPathComponent("roll/photo.cr2", isDirectory: false)
        try FileManager.default.createDirectory(
            at: photoURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try writeMinimalCR2(
            to: photoURL,
            make: "Canon",
            model: "Canon EOS 5D Mark II",
            dateTimeOriginal: "2026:06:05 01:38:05"
        )
        let extracted = ImageIOPhotoMetadataExtractor().extract(from: photoURL)
        XCTAssertEqual(extracted.cameraMake, "Canon")
        XCTAssertEqual(extracted.cameraModel, "Canon EOS 5D Mark II")
        let originalData = try Data(contentsOf: photoURL)

        let override = FilmModeOverride(year: 1998, month: 7, camera: "Pentax K1000", filmStock: nil, iso: nil, creator: nil, copyright: nil)
        // ImageIO's CGImageDestination API cannot create a write destination for
        // any camera-RAW UTI at all -- this is a hard API limitation, not a
        // missing allowlist entry, so this must fail with unsupportedImageType
        // specifically (never unreadableSource; ImageIO reads RAW files fine).
        XCTAssertThrowsError(try ImageIOPhotoMetadataWriter().write(override: override, to: photoURL)) { error in
            guard case ImageIOPhotoMetadataWriterError.unsupportedImageType(let uti) = error else {
                XCTFail("Expected unsupportedImageType, got \(error)")
                return
            }
            // ImageIO returns nil ("unknown") for a minimal synthetic CR2 without a
            // full lossless-JPEG RAW slice (and "com.canon.cr2-raw-image" for a real
            // camera CR2); either way it is outside writableUTIs and must be rejected.
            XCTAssertFalse(["public.jpeg", "public.tiff", "public.heic", "public.png"].contains(uti))
        }

        let afterData = try Data(contentsOf: photoURL)
        XCTAssertEqual(originalData, afterData)
    }

    func testWriteThrowsForUnreadableSourceAndLeavesFileUntouched() throws {
        let fileURL = tempRoot.appendingPathComponent("roll/not-an-image.jpg", isDirectory: false)
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data(repeating: 0x00, count: 32).write(to: fileURL)
        let originalData = try Data(contentsOf: fileURL)

        let override = FilmModeOverride(year: 2000, month: 1, camera: "Test Camera", filmStock: nil, iso: nil, creator: nil, copyright: nil)
        // ImageIO may treat this as either an unrecognized container (unreadableSource)
        // or a recognized-but-unsupported one (unsupportedImageType) depending on how
        // lazily it inspects the bytes; either way it must reject, not crash or write.
        XCTAssertThrowsError(try ImageIOPhotoMetadataWriter().write(override: override, to: fileURL)) { error in
            switch error {
            case ImageIOPhotoMetadataWriterError.unreadableSource, ImageIOPhotoMetadataWriterError.unsupportedImageType:
                break
            default:
                XCTFail("Expected unreadableSource or unsupportedImageType, got \(error)")
            }
        }

        let afterData = try Data(contentsOf: fileURL)
        XCTAssertEqual(originalData, afterData)
    }

    private func writeTinyImage(
        to fileURL: URL,
        utType: UTType,
        tiffMake: String?,
        tiffModel: String?
    ) throws {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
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
            throw NSError(domain: "ImageIOPhotoMetadataWriterTests", code: 1)
        }

        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard let image = context.makeImage() else {
            throw NSError(domain: "ImageIOPhotoMetadataWriterTests", code: 2)
        }

        var tiffDictionary: [String: Any] = [:]
        if let tiffMake {
            tiffDictionary[kCGImagePropertyTIFFMake as String] = tiffMake
        }
        if let tiffModel {
            tiffDictionary[kCGImagePropertyTIFFModel as String] = tiffModel
        }

        var properties: [String: Any] = [:]
        if utType == .jpeg {
            properties[kCGImagePropertyExifDictionary as String] = [
                kCGImagePropertyExifDateTimeOriginal as String: "2025:03:09 13:13:11",
            ]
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
            throw NSError(domain: "ImageIOPhotoMetadataWriterTests", code: 3)
        }

        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw NSError(domain: "ImageIOPhotoMetadataWriterTests", code: 4)
        }
    }

    private func writeMinimalCR2(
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
