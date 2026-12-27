import CoreGraphics
import Foundation
import ImageIO
import FyluroCore
import UniformTypeIdentifiers
import XCTest
@testable import FyluroEngine

final class FilmModeEndToEndTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        let unique = "fyluro-film-mode-e2e-\(UUID().uuidString.lowercased())"
        tempRoot = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent(unique, isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
    }

    func testFilmModeOverridesDSLRExifAndPlacesFileByDeclaredMonthAndCameraWithoutMutatingSource() throws {
        let source = tempRoot.appendingPathComponent("source", isDirectory: true)
        let dcim = source.appendingPathComponent("DCIM", isDirectory: true)
        try FileManager.default.createDirectory(at: dcim, withIntermediateDirectories: true)

        let sourcePhotoURL = dcim.appendingPathComponent("IMG_9001.JPG", isDirectory: false)
        try writeTinyJPEG(
            to: sourcePhotoURL,
            tiffMake: "Canon",
            tiffModel: "EOS 5D Mark IV",
            dateTimeOriginal: "2026:07:14 10:00:00"
        )
        let originalSourceData = try Data(contentsOf: sourcePhotoURL)

        let dest = tempRoot.appendingPathComponent("dest", isDirectory: true)
        let override = FilmModeOverride(year: 1998, month: 7, camera: "Pentax K1000", filmStock: "Kodak Gold 200", iso: 200, creator: nil, copyright: nil)

        let request = IngestRequest(
            sourceURL: source,
            destinationURL: dest,
            sourceResolution: "explicit",
            destinationResolution: "explicit",
            pathScheme: ImportPathScheme(
                chronologicalLayout: .yearYearMonthCompact,
                includeCameraFolder: true,
                splitPhotoCompression: false
            ),
            dryRun: false,
            writePDF: false,
            maxParallelCopies: 1,
            jsonSummaryRequested: false,
            detectTimeoutSeconds: 60,
            pickSource: false,
            pickDestination: false,
            filmModeOverride: override
        )

        let collector = CommittedPathCollector()
        let session = IngestSession(request: request, logger: NoopIngestLogger(), faultInjection: .none)
        session.eventObserver = { event in
            if case let .fileCommitted(_, finalPath) = event {
                collector.record(finalPath)
            }
        }
        let result = try session.run()

        XCTAssertEqual(result.finalStatus, "completed")
        XCTAssertEqual(result.counts.committed, 1)

        let finalPath = try XCTUnwrap(collector.paths.first)
        XCTAssertTrue(finalPath.contains("/1998/199807/"), finalPath)
        XCTAssertTrue(finalPath.contains("/pentax-k1000/"), finalPath)

        let finalMetadata = ImageIOPhotoMetadataExtractor().extract(from: URL(fileURLWithPath: finalPath))
        XCTAssertNil(finalMetadata.cameraMake)
        XCTAssertEqual(finalMetadata.cameraModel, "Pentax K1000")

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let components = calendar.dateComponents(
            [.year, .month],
            from: try XCTUnwrap(finalMetadata.captureDateTime)
        )
        XCTAssertEqual(components.year, 1998)
        XCTAssertEqual(components.month, 7)

        // The original source file must never be mutated by Film Mode.
        let sourceDataAfterRun = try Data(contentsOf: sourcePhotoURL)
        XCTAssertEqual(originalSourceData, sourceDataAfterRun)
    }

    func testFilmModeSkipsRAWEXIFWriteButStillPlacesFileByDeclaredMonthAndCameraAndReportsSkipCount() throws {
        let source = tempRoot.appendingPathComponent("source", isDirectory: true)
        let dcim = source.appendingPathComponent("DCIM/100CANON", isDirectory: true)
        try FileManager.default.createDirectory(at: dcim, withIntermediateDirectories: true)

        // Synthetic Canon CR2 RAW file: ImageIO recognizes com.canon.cr2-raw-image
        // and reads EXIF Make/Model/DateTimeOriginal, but CGImageDestination
        // cannot write metadata into any camera-RAW UTI, so Film Mode must
        // skip the EXIF write while still placing the file by override.
        let sourcePhotoURL = dcim.appendingPathComponent("IMG_1765.CR2", isDirectory: false)
        try writeMinimalCR2(
            to: sourcePhotoURL,
            make: "Canon",
            model: "Canon EOS 5D Mark II",
            dateTimeOriginal: "2026:06:05 01:38:05"
        )
        let sourceMetadata = ImageIOPhotoMetadataExtractor().extract(from: sourcePhotoURL)
        XCTAssertEqual(sourceMetadata.cameraMake, "Canon")
        XCTAssertEqual(sourceMetadata.cameraModel, "Canon EOS 5D Mark II")
        let originalSourceData = try Data(contentsOf: sourcePhotoURL)

        let dest = tempRoot.appendingPathComponent("dest", isDirectory: true)
        let override = FilmModeOverride(year: 1998, month: 7, camera: "Pentax K1000", filmStock: "Kodak Gold 200", iso: 200, creator: nil, copyright: nil)

        let request = IngestRequest(
            sourceURL: source,
            destinationURL: dest,
            sourceResolution: "explicit",
            destinationResolution: "explicit",
            pathScheme: ImportPathScheme(
                chronologicalLayout: .yearYearMonthCompact,
                includeCameraFolder: true,
                splitPhotoCompression: false
            ),
            dryRun: false,
            writePDF: false,
            maxParallelCopies: 1,
            jsonSummaryRequested: false,
            detectTimeoutSeconds: 60,
            pickSource: false,
            pickDestination: false,
            filmModeOverride: override
        )

        let collector = CommittedPathCollector()
        let session = IngestSession(request: request, logger: NoopIngestLogger(), faultInjection: .none)
        session.eventObserver = { event in
            if case let .fileCommitted(_, finalPath) = event {
                collector.record(finalPath)
            }
        }
        let result = try session.run()

        XCTAssertEqual(result.finalStatus, "completed")
        XCTAssertEqual(result.counts.committed, 1)
        XCTAssertEqual(result.filmModeExifSkipped, 1)
        XCTAssertEqual(result.filmModeExifApplied, 0)

        let finalPath = try XCTUnwrap(collector.paths.first)
        // Folder placement comes from the in-memory override applied during
        // planning (IngestPreparationService.applyingFilmModeOverride), which
        // runs for every photo regardless of RAW/non-RAW -- so this must be
        // correct even though the on-disk EXIF below is left untouched.
        XCTAssertTrue(finalPath.contains("/1998/199807/"), finalPath)
        XCTAssertTrue(finalPath.contains("/pentax-k1000/"), finalPath)

        // Known limitation: RAW EXIF writing isn't supported yet. This
        // assertion is expected to flip once RAW metadata writing ships.
        let finalData = try Data(contentsOf: URL(fileURLWithPath: finalPath))
        XCTAssertEqual(originalSourceData, finalData)

        let sourceDataAfterRun = try Data(contentsOf: sourcePhotoURL)
        XCTAssertEqual(originalSourceData, sourceDataAfterRun)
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

    private final class CommittedPathCollector: @unchecked Sendable {
        private let lock = NSLock()
        private(set) var paths: [String] = []
        func record(_ path: String) {
            lock.lock(); defer { lock.unlock() }
            paths.append(path)
        }
    }

    private func writeTinyJPEG(
        to fileURL: URL,
        tiffMake: String,
        tiffModel: String,
        dateTimeOriginal: String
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
            throw NSError(domain: "FilmModeEndToEndTests", code: 1)
        }

        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard let image = context.makeImage() else {
            throw NSError(domain: "FilmModeEndToEndTests", code: 2)
        }

        let properties: [String: Any] = [
            kCGImagePropertyTIFFDictionary as String: [
                kCGImagePropertyTIFFMake as String: tiffMake,
                kCGImagePropertyTIFFModel as String: tiffModel,
            ],
            kCGImagePropertyExifDictionary as String: [
                kCGImagePropertyExifDateTimeOriginal as String: dateTimeOriginal,
            ],
        ]

        guard let destination = CGImageDestinationCreateWithURL(
            fileURL as CFURL,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            throw NSError(domain: "FilmModeEndToEndTests", code: 3)
        }

        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw NSError(domain: "FilmModeEndToEndTests", code: 4)
        }
    }

    func testFilmModeRendersDayTokensAs01UnderCustomTemplate() throws {
        let source = tempRoot.appendingPathComponent("source-day", isDirectory: true)
        let dcim = source.appendingPathComponent("DCIM", isDirectory: true)
        try FileManager.default.createDirectory(at: dcim, withIntermediateDirectories: true)

        let sourcePhotoURL = dcim.appendingPathComponent("IMG_9101.JPG", isDirectory: false)
        try writeTinyJPEG(
            to: sourcePhotoURL,
            tiffMake: "Canon",
            tiffModel: "EOS 5D Mark IV",
            dateTimeOriginal: "2026:07:14 10:00:00"
        )

        let dest = tempRoot.appendingPathComponent("dest-day", isDirectory: true)
        let template = try FolderTemplate(canonicalString: "{YYYY}/{YYYY}-{MM}-{DD}/{YYYYMMDD}/{camera_model}/{media_type}")
        let override = FilmModeOverride(
            year: 1998,
            month: 7,
            camera: "Pentax K1000",
            filmStock: "Kodak Gold 200",
            iso: 200,
            creator: nil,
            copyright: nil
        )
        let request = IngestRequest(
            sourceURL: source,
            destinationURL: dest,
            sourceResolution: "explicit",
            destinationResolution: "explicit",
            pathScheme: ImportPathScheme(template: template),
            dryRun: false,
            writePDF: false,
            maxParallelCopies: 1,
            jsonSummaryRequested: false,
            detectTimeoutSeconds: 60,
            pickSource: false,
            pickDestination: false,
            filmModeOverride: override
        )

        let collector = CommittedPathCollector()
        let session = IngestSession(request: request, logger: NoopIngestLogger(), faultInjection: .none)
        session.eventObserver = { event in
            if case let .fileCommitted(_, finalPath) = event {
                collector.record(finalPath)
            }
        }
        let result = try session.run()

        XCTAssertEqual(result.finalStatus, "completed")
        XCTAssertEqual(result.counts.committed, 1)
        let finalPath = try XCTUnwrap(collector.paths.first)
        XCTAssertTrue(finalPath.contains("/1998/1998-07-01/19980701/pentax-k1000/Photos/IMG_9101.JPG"), finalPath)
    }

    func testFilmModeOptionARewritesWritablePhotoWhileDeduplicatingRAWAndSidecar() throws {
        let source = tempRoot.appendingPathComponent("source-opt-a", isDirectory: true)
        let dcim = source.appendingPathComponent("DCIM", isDirectory: true)
        try FileManager.default.createDirectory(at: dcim, withIntermediateDirectories: true)

        let sourceJPG = dcim.appendingPathComponent("IMG_0001.JPG", isDirectory: false)
        try writeTinyJPEG(
            to: sourceJPG,
            tiffMake: "Canon",
            tiffModel: "EOS 5D Mark IV",
            dateTimeOriginal: "2026:07:14 10:00:00"
        )
        let sourceCR2 = dcim.appendingPathComponent("IMG_0002.CR2", isDirectory: false)
        try writeMinimalCR2(
            to: sourceCR2,
            make: "Canon",
            model: "Canon EOS 5D Mark II",
            dateTimeOriginal: "2026:06:05 01:38:05"
        )
        let sourceXMP = dcim.appendingPathComponent("IMG_0001.XMP", isDirectory: false)
        let xmpData = Data("<x:xmpmeta/>".utf8)
        try xmpData.write(to: sourceXMP)

        let originalJPGData = try Data(contentsOf: sourceJPG)
        let originalCR2Data = try Data(contentsOf: sourceCR2)

        let dest = tempRoot.appendingPathComponent("dest-opt-a", isDirectory: true)
        let preseededDir = dest.appendingPathComponent("1998/199807/pentax-k1000/Photos", isDirectory: true)
        try FileManager.default.createDirectory(at: preseededDir, withIntermediateDirectories: true)
        try originalJPGData.write(to: preseededDir.appendingPathComponent("IMG_0001.JPG"))
        try originalCR2Data.write(to: preseededDir.appendingPathComponent("IMG_0002.CR2"))
        try xmpData.write(to: preseededDir.appendingPathComponent("IMG_0001.XMP"))

        let override = FilmModeOverride(
            year: 1998,
            month: 7,
            camera: "Pentax K1000",
            filmStock: "Kodak Gold 200",
            iso: 200,
            creator: nil,
            copyright: nil
        )
        let request = IngestRequest(
            sourceURL: source,
            destinationURL: dest,
            sourceResolution: "explicit",
            destinationResolution: "explicit",
            pathScheme: ImportPathScheme(
                chronologicalLayout: .yearYearMonthCompact,
                includeCameraFolder: true,
                splitPhotoCompression: false
            ),
            dryRun: false,
            writePDF: false,
            maxParallelCopies: 1,
            jsonSummaryRequested: false,
            detectTimeoutSeconds: 60,
            pickSource: false,
            pickDestination: false,
            filmModeOverride: override
        )

        let result = try IngestSession(request: request, logger: NoopIngestLogger(), faultInjection: .none).run()
        XCTAssertEqual(result.finalStatus, "completed")
        XCTAssertEqual(result.counts.committed, 1)
        XCTAssertEqual(result.counts.conflictsRenamed, 1)
        XCTAssertEqual(result.counts.duplicateNotCopied, 2)
        XCTAssertEqual(result.filmModeExifApplied, 1)
        XCTAssertEqual(result.filmModeExifSkipped, 0)

        let originalLibraryJPG = try Data(contentsOf: preseededDir.appendingPathComponent("IMG_0001.JPG"))
        XCTAssertEqual(originalLibraryJPG, originalJPGData)

        let renamedLibraryJPGURL = preseededDir.appendingPathComponent("IMG_0001-1.JPG")
        XCTAssertTrue(FileManager.default.fileExists(atPath: renamedLibraryJPGURL.path))
        let rewrittenMeta = ImageIOPhotoMetadataExtractor().extract(from: renamedLibraryJPGURL)
        XCTAssertEqual(rewrittenMeta.cameraModel, "Pentax K1000")
    }
}
