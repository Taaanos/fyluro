import Foundation
import XCTest
@testable import FyluroCore
@testable import FyluroEngine

final class DestinationPreviewInspectorTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("fyluro-preview-inspector-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
        try super.tearDownWithError()
    }

    private func makeDate(year: Int, month: Int, day: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .autoupdatingCurrent
        return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
    }

    private func writeFile(at url: URL, contents: Data) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try contents.write(to: url)
    }

    private func makePreparation(candidates: [MediaCandidate]) -> IngestPreparation {
        let labeler = CameraLabeler.forRun(usingUserCatalog: false)
        let inferences = Dictionary(uniqueKeysWithValues: candidates.map { ($0.absolutePath, labeler.infer(for: $0)) })
        let photoBytes = candidates.filter { $0.mediaType == .photo }.reduce(Int64(0)) { $0 + $1.sizeBytes }
        let videoBytes = candidates.filter { $0.mediaType == .video }.reduce(Int64(0)) { $0 + $1.sizeBytes }
        let audioBytes = candidates.filter { $0.mediaType == .audio }.reduce(Int64(0)) { $0 + $1.sizeBytes }
        return IngestPreparation(
            scanSummary: ScanSummary(
                candidates: candidates,
                photoCount: candidates.filter { $0.mediaType == .photo }.count,
                videoCount: candidates.filter { $0.mediaType == .video }.count,
                audioCount: candidates.filter { $0.mediaType == .audio }.count,
                photoBytes: photoBytes,
                videoBytes: videoBytes,
                audioBytes: audioBytes,
                filesInTypicalLocations: candidates.count,
                filesOutsideTypicalLocations: 0,
                errors: [],
                warnings: []
            ),
            cameraInferenceByPath: inferences,
            plan: nil
        )
    }

    func testFreshExistingCollisionChainAndNonRegularEntries() throws {
        let sourceDir = tempRoot.appendingPathComponent("card", isDirectory: true)
        let destDir = tempRoot.appendingPathComponent("dest", isDirectory: true)
        try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
        let captureDate = makeDate(year: 2026, month: 5, day: 28)

        let freshData = Data(repeating: 0x01, count: 100)
        let sameSizeData = Data(repeating: 0x02, count: 200)
        let collisionData = Data(repeating: 0x03, count: 300)
        let symlinkedData = Data(repeating: 0x04, count: 400)
        let dirOccupiedData = Data(repeating: 0x05, count: 500)

        let freshURL = sourceDir.appendingPathComponent("DCIM/FRESH.JPG")
        let sameSizeURL = sourceDir.appendingPathComponent("DCIM/SAME.JPG")
        let collisionURL = sourceDir.appendingPathComponent("DCIM/COLL.JPG")
        let symlinkURL = sourceDir.appendingPathComponent("DCIM/LINK.JPG")
        let dirOccupiedURL = sourceDir.appendingPathComponent("DCIM/DIR.JPG")

        try writeFile(at: freshURL, contents: freshData)
        try writeFile(at: sameSizeURL, contents: sameSizeData)
        try writeFile(at: collisionURL, contents: collisionData)
        try writeFile(at: symlinkURL, contents: symlinkedData)
        try writeFile(at: dirOccupiedURL, contents: dirOccupiedData)

        func photoCandidate(_ url: URL, name: String, size: Int) -> MediaCandidate {
            MediaCandidate(
                absolutePath: url.path,
                relativePath: "DCIM/\(name)",
                mediaType: .photo,
                sizeBytes: Int64(size),
                mtime: captureDate,
                photoMetadata: PhotoMetadata(
                    captureDateTime: captureDate,
                    captureDateSource: .dateTimeOriginal,
                    cameraMake: "Sony",
                    cameraModel: "ILCE-7M4",
                    cameraSerial: nil
                )
            )
        }

        let prep = makePreparation(candidates: [
            photoCandidate(freshURL, name: "FRESH.JPG", size: 100),
            photoCandidate(sameSizeURL, name: "SAME.JPG", size: 200),
            photoCandidate(collisionURL, name: "COLL.JPG", size: 300),
            photoCandidate(symlinkURL, name: "LINK.JPG", size: 400),
            photoCandidate(dirOccupiedURL, name: "DIR.JPG", size: 500),
        ])

        // Fresh destination counts every byte as new.
        let freshResult = DestinationPreviewInspector.inspect(
            preparation: prep,
            destinationURL: destDir,
            pathScheme: .default,
            useCameraCatalog: false,
            filmModeOverride: nil
        )
        XCTAssertEqual(freshResult.estimatedNewBytes, 1_500)
        XCTAssertEqual(freshResult.estimatedExistingBytes, 0)
        XCTAssertEqual(freshResult.estimatedExistingCount, 0)
        XCTAssertTrue(freshResult.nonMatchingOccupiedPaths.isEmpty)
        XCTAssertTrue(freshResult.sameSizeExistingPathsBySourcePath.isEmpty)

        // Seed destination with same-size (different bytes), collision chain, symlink, and directory entry.
        let leafDir = destDir.appendingPathComponent("2026/202605/ilce-7m4/Photos", isDirectory: true)
        try writeFile(at: leafDir.appendingPathComponent("SAME.JPG"), contents: Data(repeating: 0xFF, count: 200))
        try writeFile(at: leafDir.appendingPathComponent("COLL.JPG"), contents: Data(repeating: 0xAA, count: 10))
        try writeFile(at: leafDir.appendingPathComponent("COLL-1.JPG"), contents: Data(repeating: 0xBB, count: 20))

        let outsideFile = tempRoot.appendingPathComponent("outside.jpg")
        try Data(repeating: 0x04, count: 400).write(to: outsideFile)
        try FileManager.default.createSymbolicLink(
            at: leafDir.appendingPathComponent("LINK.JPG"),
            withDestinationURL: outsideFile
        )
        try FileManager.default.createDirectory(
            at: leafDir.appendingPathComponent("DIR.JPG"),
            withIntermediateDirectories: true
        )

        let seeded = DestinationPreviewInspector.inspect(
            preparation: prep,
            destinationURL: destDir,
            pathScheme: .default,
            useCameraCatalog: false,
            filmModeOverride: nil
        )
        XCTAssertEqual(seeded.estimatedExistingCount, 1)
        XCTAssertEqual(seeded.estimatedExistingBytes, 200)
        XCTAssertEqual(seeded.estimatedNewBytes, 1_300)
        XCTAssertEqual(
            seeded.sameSizeExistingPathsBySourcePath[sameSizeURL.path],
            leafDir.appendingPathComponent("SAME.JPG").path
        )
        XCTAssertTrue(seeded.nonMatchingOccupiedPaths.contains(leafDir.appendingPathComponent("COLL.JPG").path))
        XCTAssertTrue(seeded.nonMatchingOccupiedPaths.contains(leafDir.appendingPathComponent("COLL-1.JPG").path))
        XCTAssertTrue(seeded.nonMatchingOccupiedPaths.contains(leafDir.appendingPathComponent("LINK.JPG").path))
        XCTAssertTrue(seeded.nonMatchingOccupiedPaths.contains(leafDir.appendingPathComponent("DIR.JPG").path))
    }

    func testFilmModeOptionAAndDatalessSafety() throws {
        let sourceDir = tempRoot.appendingPathComponent("card", isDirectory: true)
        let destDir = tempRoot.appendingPathComponent("dest", isDirectory: true)
        let captureDate = makeDate(year: 2026, month: 5, day: 1)

        let jpegData = Data(repeating: 0x10, count: 100)
        let rawData = Data(repeating: 0x20, count: 250)
        let sidecarData = Data(repeating: 0x30, count: 50)

        let jpegURL = sourceDir.appendingPathComponent("DCIM/SHOT.JPG")
        let rawURL = sourceDir.appendingPathComponent("DCIM/SHOT.DNG")
        let sidecarURL = sourceDir.appendingPathComponent("DCIM/SHOT.XMP")

        try writeFile(at: jpegURL, contents: jpegData)
        try writeFile(at: rawURL, contents: rawData)
        try writeFile(at: sidecarURL, contents: sidecarData)

        let filmOverride = FilmModeOverride(
            year: 2026,
            month: 5,
            camera: "Leica M6",
            filmStock: nil,
            iso: nil,
            creator: nil,
            copyright: nil
        )
        let leafDir = destDir.appendingPathComponent("2026/202605/leica-m6/Photos", isDirectory: true)
        try writeFile(at: leafDir.appendingPathComponent("SHOT.JPG"), contents: jpegData)
        try writeFile(at: leafDir.appendingPathComponent("SHOT.DNG"), contents: rawData)
        try writeFile(at: leafDir.appendingPathComponent("SHOT.XMP"), contents: sidecarData)

        let candidates = [
            MediaCandidate(
                absolutePath: jpegURL.path,
                relativePath: "DCIM/SHOT.JPG",
                mediaType: .photo,
                sizeBytes: Int64(jpegData.count),
                mtime: captureDate,
                photoMetadata: PhotoMetadata(
                    captureDateTime: captureDate,
                    captureDateSource: .dateTimeOriginal,
                    cameraMake: "Sony",
                    cameraModel: "ILCE-7M4",
                    cameraSerial: nil
                ),
                sidecars: [
                    MediaSidecar(
                        absolutePath: sidecarURL.path,
                        relativePath: "DCIM/SHOT.XMP",
                        sizeBytes: Int64(sidecarData.count),
                        mtime: captureDate,
                        creationDate: captureDate,
                        fileExtension: "xmp"
                    ),
                ]
            ),
            MediaCandidate(
                absolutePath: rawURL.path,
                relativePath: "DCIM/SHOT.DNG",
                mediaType: .photo,
                sizeBytes: Int64(rawData.count),
                mtime: captureDate,
                photoMetadata: PhotoMetadata(
                    captureDateTime: captureDate,
                    captureDateSource: .dateTimeOriginal,
                    cameraMake: "Sony",
                    cameraModel: "ILCE-7M4",
                    cameraSerial: nil
                )
            ),
        ]
        let prep = makePreparation(candidates: candidates)

        let filmResult = DestinationPreviewInspector.inspect(
            preparation: prep,
            destinationURL: destDir,
            pathScheme: .default,
            useCameraCatalog: false,
            filmModeOverride: filmOverride
        )
        // Writable JPEG is never skipped in Film Mode (I-4); unmodified RAW and sidecar match.
        XCTAssertEqual(filmResult.estimatedNewBytes, 100)
        XCTAssertEqual(filmResult.estimatedExistingBytes, 300)
        XCTAssertEqual(filmResult.estimatedExistingCount, 2)
        XCTAssertTrue(filmResult.nonMatchingOccupiedPaths.contains(leafDir.appendingPathComponent("SHOT.JPG").path))
        XCTAssertEqual(
            filmResult.sameSizeExistingPathsBySourcePath[rawURL.path],
            leafDir.appendingPathComponent("SHOT.DNG").path
        )
        XCTAssertEqual(
            filmResult.sameSizeExistingPathsBySourcePath[sidecarURL.path],
            leafDir.appendingPathComponent("SHOT.XMP").path
        )

        // SF_DATALESS entries fail fast inside fstatat and never match as existing files.
        let datalessHooks = SafeDestinationFileOpener.Hooks(
            isDataless: { _ in true },
            disableOSCache: { _ in 0 }
        )
        let datalessResult = DestinationPreviewInspector.inspect(
            preparation: prep,
            destinationURL: destDir,
            pathScheme: .default,
            useCameraCatalog: false,
            filmModeOverride: filmOverride,
            fileOpenerHooks: datalessHooks
        )
        XCTAssertEqual(datalessResult.estimatedNewBytes, 400)
        XCTAssertEqual(datalessResult.estimatedExistingCount, 0)
        XCTAssertEqual(datalessResult.nonMatchingOccupiedPaths.count, 3)
    }
}
