import CoreGraphics
import Foundation
import ImageIO
import FyluroCore
import FyluroTestSupport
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
        try SyntheticMediaFixtures.writeTinyJPEG(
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
        try SyntheticMediaFixtures.writeMinimalCR2(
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

    private final class CommittedPathCollector: @unchecked Sendable {
        private let lock = NSLock()
        private(set) var paths: [String] = []
        func record(_ path: String) {
            lock.lock(); defer { lock.unlock() }
            paths.append(path)
        }
    }

    func testFilmModeRendersDayTokensAs01UnderCustomTemplate() throws {
        let source = tempRoot.appendingPathComponent("source-day", isDirectory: true)
        let dcim = source.appendingPathComponent("DCIM", isDirectory: true)
        try FileManager.default.createDirectory(at: dcim, withIntermediateDirectories: true)

        let sourcePhotoURL = dcim.appendingPathComponent("IMG_9101.JPG", isDirectory: false)
        try SyntheticMediaFixtures.writeTinyJPEG(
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
        try SyntheticMediaFixtures.writeTinyJPEG(
            to: sourceJPG,
            tiffMake: "Canon",
            tiffModel: "EOS 5D Mark IV",
            dateTimeOriginal: "2026:07:14 10:00:00"
        )
        let sourceCR2 = dcim.appendingPathComponent("IMG_0002.CR2", isDirectory: false)
        try SyntheticMediaFixtures.writeMinimalCR2(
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

    func testFilmModeAppliesEXIFFor255ByteFilename() throws {
        let longName = String(repeating: "L", count: 251) + ".JPG"
        XCTAssertEqual(longName.utf8.count, 255)

        let source = tempRoot.appendingPathComponent("source-long", isDirectory: true)
        let dcim = source.appendingPathComponent("DCIM", isDirectory: true)
        try FileManager.default.createDirectory(at: dcim, withIntermediateDirectories: true)

        let shortURL = dcim.appendingPathComponent("seed.JPG", isDirectory: false)
        let sourcePhotoURL = dcim.appendingPathComponent(longName, isDirectory: false)
        // CGImageDestinationCreateWithURL rejects 255-byte filenames directly, so seed and rename.
        try SyntheticMediaFixtures.writeTinyJPEG(
            to: shortURL,
            tiffMake: "Canon",
            tiffModel: "EOS 5D Mark IV",
            dateTimeOriginal: "2026:07:14 10:00:00"
        )
        try FileManager.default.moveItem(at: shortURL, to: sourcePhotoURL)
        let originalSourceData = try Data(contentsOf: sourcePhotoURL)

        let dest = tempRoot.appendingPathComponent("dest-long", isDirectory: true)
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
        XCTAssertEqual(result.filmModeExifApplied, 1)
        XCTAssertEqual(result.filmModeExifSkipped, 0)

        let finalPath = try XCTUnwrap(collector.paths.first)
        XCTAssertTrue(finalPath.hasSuffix("/1998/199807/pentax-k1000/Photos/\(longName)"), finalPath)

        let finalURL = URL(fileURLWithPath: finalPath)
        let finalMetadata = ImageIOPhotoMetadataExtractor().extract(from: finalURL)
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

        XCTAssertEqual(try Data(contentsOf: sourcePhotoURL), originalSourceData)
        let entries = try FileManager.default.contentsOfDirectory(
            atPath: finalURL.deletingLastPathComponent().path
        )
        XCTAssertEqual(entries, [longName])
    }
}
