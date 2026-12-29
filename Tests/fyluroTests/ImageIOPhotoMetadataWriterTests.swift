import CoreGraphics
import Foundation
import FyluroTestSupport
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
        try SyntheticMediaFixtures.writeTinyImage(to: photoURL, utType: .jpeg, tiffMake: "Canon", tiffModel: "EOS 5D Mark IV")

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
        try SyntheticMediaFixtures.writeTinyImage(to: photoURL, utType: .jpeg, tiffMake: "Canon", tiffModel: "EOS 5D Mark IV")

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
        try SyntheticMediaFixtures.writeTinyImage(to: fileURL, utType: .gif, tiffMake: nil, tiffModel: nil)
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
        try SyntheticMediaFixtures.writeMinimalCR2(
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

    func testWriteSucceedsFor255ByteFilenameAndLeavesNoTempFile() throws {
        let longName = String(repeating: "a", count: 251) + ".jpg"
        XCTAssertEqual(longName.utf8.count, 255)

        let directoryURL = tempRoot.appendingPathComponent("roll", isDirectory: true)
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        let shortURL = directoryURL.appendingPathComponent("seed.jpg", isDirectory: false)
        let photoURL = directoryURL.appendingPathComponent(longName, isDirectory: false)
        // CGImageDestinationCreateWithURL rejects 255-byte filenames directly, so seed and rename.
        try SyntheticMediaFixtures.writeTinyImage(to: shortURL, utType: .jpeg, tiffMake: "Canon", tiffModel: "EOS 5D Mark IV")
        try FileManager.default.moveItem(at: shortURL, to: photoURL)

        let override = FilmModeOverride(
            year: 1998,
            month: 7,
            camera: "Pentax K1000",
            filmStock: "Kodak Gold 200",
            iso: 200,
            creator: nil,
            copyright: nil
        )
        try ImageIOPhotoMetadataWriter().write(override: override, to: photoURL)

        let metadata = ImageIOPhotoMetadataExtractor().extract(from: photoURL)
        XCTAssertNil(metadata.cameraMake)
        XCTAssertEqual(metadata.cameraModel, "Pentax K1000")
        XCTAssertEqual(metadata.captureDateSource, .dateTimeOriginal)

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let components = calendar.dateComponents(
            [.year, .month, .day],
            from: try XCTUnwrap(metadata.captureDateTime)
        )
        XCTAssertEqual(components.year, 1998)
        XCTAssertEqual(components.month, 7)
        XCTAssertEqual(components.day, 1)

        let entries = try FileManager.default.contentsOfDirectory(atPath: directoryURL.path)
        XCTAssertEqual(entries, [longName])
    }
}
