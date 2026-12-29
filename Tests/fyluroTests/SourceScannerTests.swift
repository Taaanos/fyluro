import Foundation
import XCTest
@testable import FyluroCore

final class SourceScannerTests: XCTestCase {
    private var tempRoot: URL!
    private var externalDirectories: [URL] = []

    override func setUpWithError() throws {
        let unique = "fyluro-tests-\(UUID().uuidString.lowercased())"
        tempRoot = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent(unique, isDirectory: true)

        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
        for external in externalDirectories {
            try? FileManager.default.removeItem(at: external)
        }
        externalDirectories = []
    }

    func testScanExcludesHiddenAndSystemEntriesAndCountsMedia() throws {
        try createFile(path: "DCIM/100MEDIA/IMG_0001.JPG", bytes: 10)
        try createFile(path: "DCIM/100MEDIA/clip001.MOV", bytes: 20)
        try createFile(path: ".Trashes/hidden.jpg", bytes: 30)
        try createFile(path: "System Volume Information/sys.mp4", bytes: 40)
        try createFile(path: "docs/readme.txt", bytes: 50)

        let summary = try SourceScanner().scan(sourceRoot: tempRoot)

        XCTAssertEqual(summary.photoCount, 1)
        XCTAssertEqual(summary.videoCount, 1)
        XCTAssertEqual(summary.photoBytes, 10)
        XCTAssertEqual(summary.videoBytes, 20)
        XCTAssertEqual(summary.candidates.count, 2)

        let orderedRelativePaths = summary.candidates.map(\.relativePath)
        XCTAssertEqual(orderedRelativePaths, ["DCIM/100MEDIA/clip001.MOV", "DCIM/100MEDIA/IMG_0001.JPG"])
    }

    func testScanIncludesMediaInsidePackageDirectories() throws {
        var packageURL = tempRoot.appendingPathComponent("PRIVATE/AVCHD", isDirectory: true)
        try FileManager.default.createDirectory(at: packageURL, withIntermediateDirectories: true)
        var packageValues = URLResourceValues()
        packageValues.isPackage = true
        try packageURL.setResourceValues(packageValues)
        try createFile(path: "PRIVATE/AVCHD/BDMV/STREAM/00000.MTS", bytes: 42)

        XCTAssertEqual(try packageURL.resourceValues(forKeys: [.isPackageKey]).isPackage, true)

        let summary = try SourceScanner().scan(sourceRoot: tempRoot)

        XCTAssertEqual(summary.videoCount, 1)
        XCTAssertEqual(summary.photoCount, 0)
        XCTAssertEqual(summary.candidates.count, 1)
        XCTAssertEqual(summary.candidates.first?.relativePath, "PRIVATE/AVCHD/BDMV/STREAM/00000.MTS")
    }

    func testScanWarnsForLargeUnknownExtensionInTypicalMediaLocation() throws {
        try createFile(path: "PRIVATE/CLIP_0001.MYSTERY", bytes: 2_048)

        let summary = try SourceScanner(unknownLargeFileWarningThresholdBytes: 1_024).scan(sourceRoot: tempRoot)

        XCTAssertEqual(summary.candidates.count, 0)
        XCTAssertEqual(summary.warnings.count, 1)
        XCTAssertEqual(summary.warnings.first?.path, "PRIVATE/CLIP_0001.MYSTERY")
        XCTAssertEqual(summary.warnings.first?.fileExtension, "mystery")
        XCTAssertEqual(summary.warnings.first?.sizeBytes, 2_048)
    }

    func testScanDoesNotWarnForUnknownExtensionOutsideTypicalMediaLocation() throws {
        try createFile(path: "docs/CLIP_0001.MYSTERY", bytes: 2_048)

        let summary = try SourceScanner(unknownLargeFileWarningThresholdBytes: 1_024).scan(sourceRoot: tempRoot)

        XCTAssertEqual(summary.candidates.count, 0)
        XCTAssertTrue(summary.warnings.isEmpty)
    }

    func testScanProducesDeterministicOrder() throws {
        try createFile(path: "DCIM/B/IMG_10.JPG", bytes: 1)
        try createFile(path: "DCIM/A/IMG_2.JPG", bytes: 1)
        try createFile(path: "DCIM/A/IMG_1.JPG", bytes: 1)

        let summary = try SourceScanner().scan(sourceRoot: tempRoot)

        XCTAssertEqual(summary.candidates.map(\.relativePath), [
            "DCIM/A/IMG_1.JPG",
            "DCIM/A/IMG_2.JPG",
            "DCIM/B/IMG_10.JPG",
        ])
    }

    func testScanDiscoversSupportedSidecarsByBasename() throws {
        try createFile(path: "DCIM/100MEDIA/IMG_0001.CR2", bytes: 10)
        try createFile(path: "DCIM/100MEDIA/IMG_0001.XMP", bytes: 11)
        try createFile(path: "DCIM/100MEDIA/IMG_0001.AAE", bytes: 12)
        try createFile(path: "DCIM/100MEDIA/IMG_0001_IGNORED.JSON", bytes: 13)

        let summary = try SourceScanner().scan(sourceRoot: tempRoot)
        let candidate = try XCTUnwrap(summary.candidates.first { $0.relativePath == "DCIM/100MEDIA/IMG_0001.CR2" })

        XCTAssertEqual(candidate.sidecars.map(\.relativePath), [
            "DCIM/100MEDIA/IMG_0001.XMP",
            "DCIM/100MEDIA/IMG_0001.AAE",
        ])
    }

    func testScanDiscoversSonyXMLSidecarVariantWithMIndexSuffix() throws {
        try createFile(path: "DCIM/100MEDIA/20251219_C3501.MP4", bytes: 10)
        try createFile(path: "DCIM/100MEDIA/20251219_C3501M01.XML", bytes: 11)
        try createFile(path: "DCIM/100MEDIA/20251219_C3501A01.XML", bytes: 12)

        let summary = try SourceScanner().scan(sourceRoot: tempRoot)
        let candidate = try XCTUnwrap(summary.candidates.first {
            $0.relativePath == "DCIM/100MEDIA/20251219_C3501.MP4"
        })

        XCTAssertEqual(candidate.sidecars.map(\.relativePath), [
            "DCIM/100MEDIA/20251219_C3501M01.XML",
        ])
    }

    func testScanTreatsSameBasenameWAVAsVideoSidecarNotStandaloneAudioCandidate() throws {
        try createFile(path: "DCIM/DJI_001/DJI_20240126093104_0012_D.MP4", bytes: 100)
        try createFile(path: "DCIM/DJI_001/DJI_20240126093104_0012_D.WAV", bytes: 50)

        let summary = try SourceScanner().scan(sourceRoot: tempRoot)

        XCTAssertEqual(summary.candidates.count, 1)
        XCTAssertEqual(summary.videoCount, 1)
        XCTAssertEqual(summary.audioCount, 0)

        let video = try XCTUnwrap(summary.candidates.first)
        XCTAssertEqual(video.mediaType, .video)
        XCTAssertEqual(video.sidecars.map(\.relativePath), [
            "DCIM/DJI_001/DJI_20240126093104_0012_D.WAV",
        ])
    }

    func testScanTreatsOrphanWAVWithNoMatchingVideoAsStandaloneAudioCandidate() throws {
        try createFile(path: "DCIM/RECORDER/orphan-recording.WAV", bytes: 50)

        let summary = try SourceScanner().scan(sourceRoot: tempRoot)

        XCTAssertEqual(summary.candidates.count, 1)
        XCTAssertEqual(summary.audioCount, 1)
        XCTAssertEqual(summary.videoCount, 0)
        XCTAssertEqual(summary.candidates.first?.mediaType, .audio)
        XCTAssertEqual(summary.candidates.first?.relativePath, "DCIM/RECORDER/orphan-recording.WAV")
    }

    func testScanRecognizesStandaloneAudioExtensionsWithNoVideoCompanionCheck() throws {
        try createFile(path: "DCIM/recording.m4a", bytes: 10)
        try createFile(path: "DCIM/recording.mp3", bytes: 10)
        try createFile(path: "DCIM/recording.aac", bytes: 10)
        // A same-basename video sibling should NOT pull these into sidecar
        // status -- only `.wav` participates in the video-companion check.
        try createFile(path: "DCIM/recording.mp4", bytes: 10)

        let summary = try SourceScanner().scan(sourceRoot: tempRoot)

        XCTAssertEqual(summary.audioCount, 3)
        XCTAssertEqual(summary.videoCount, 1)
        XCTAssertEqual(summary.candidates.count, 4)
    }

    func testPreviewScanUsesPreviewVideoMetadataExtractor() throws {
        let fileURL = try createFile(path: "PRIVATE/clip.MP4", bytes: 123)
        let explicitMtime = Date(timeIntervalSince1970: 1_704_200_000)
        try FileManager.default.setAttributes([.modificationDate: explicitMtime], ofItemAtPath: fileURL.path)

        let deepExtractor = CountingVideoMetadataExtractor()
        let previewExtractor = CountingVideoMetadataExtractor()
        let scanner = SourceScanner(
            photoMetadataExtractor: StubPhotoMetadataExtractor(metadataByFilename: [:]),
            videoMetadataExtractor: deepExtractor,
            previewVideoMetadataExtractor: previewExtractor
        )

        let summary = try scanner.scan(sourceRoot: tempRoot, mode: .preview)
        let item = try XCTUnwrap(summary.candidates.first)
        let metadata = try XCTUnwrap(item.videoMetadata)

        XCTAssertEqual(deepExtractor.callCount, 0)
        XCTAssertEqual(previewExtractor.callCount, 1)
        XCTAssertEqual(metadata.captureDateSource, .creationTime)
        XCTAssertFalse(metadata.usedFallback)
        XCTAssertEqual(metadata.captureDateTime.timeIntervalSince1970, explicitMtime.timeIntervalSince1970 + 10, accuracy: 1)
        XCTAssertEqual(metadata.cameraMake, "Sony")
        XCTAssertEqual(metadata.cameraModel, "FX3")
        XCTAssertEqual(metadata.cameraSerial, "12345678")
    }

    func testScanRecordsUnreadableFileAsErrorAndStillScansOtherFiles() throws {
        try createFile(path: "DCIM/100MEDIA/IMG_0001.JPG", bytes: 10)
        let unreadableURL = try createFile(path: "DCIM/100MEDIA/IMG_0002.JPG", bytes: 10)
        try createFile(path: "DCIM/100MEDIA/IMG_0003.JPG", bytes: 10)

        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: unreadableURL.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: unreadableURL.path)
        }

        let summary = try SourceScanner().scan(sourceRoot: tempRoot)

        XCTAssertEqual(
            summary.candidates.map(\.relativePath).sorted(),
            ["DCIM/100MEDIA/IMG_0001.JPG", "DCIM/100MEDIA/IMG_0003.JPG"]
        )
        XCTAssertEqual(summary.errors.count, 1)
        XCTAssertEqual(summary.errors.first?.path.hasSuffix("DCIM/100MEDIA/IMG_0002.JPG"), true)
        XCTAssertEqual(summary.errors.first?.message, "File is not readable")
    }

    func testScanSkipsSymbolicLinkedFileAndWarnsWithoutFollowingTarget() throws {
        try createFile(path: "DCIM/100MEDIA/IMG_0001.JPG", bytes: 10)

        let externalRoot = try makeExternalDirectory()
        let outsideFile = externalRoot.appendingPathComponent("secret.JPG", isDirectory: false)
        FileManager.default.createFile(atPath: outsideFile.path, contents: Data(repeating: 0x41, count: 16))

        let symlinkURL = tempRoot.appendingPathComponent("DCIM/100MEDIA/escape.JPG", isDirectory: false)
        try FileManager.default.createSymbolicLink(
            atPath: symlinkURL.path,
            withDestinationPath: outsideFile.path
        )

        let summary = try SourceScanner().scan(sourceRoot: tempRoot)

        XCTAssertEqual(summary.candidates.map(\.relativePath), ["DCIM/100MEDIA/IMG_0001.JPG"])
        XCTAssertFalse(summary.candidates.contains { $0.relativePath.hasSuffix("escape.JPG") })
        XCTAssertFalse(summary.candidates.contains { $0.absolutePath == outsideFile.standardizedFileURL.path })
        XCTAssertTrue(summary.errors.isEmpty)

        let symlinkWarnings = summary.warnings.filter { $0.category == .symbolicLinkSkipped }
        XCTAssertEqual(symlinkWarnings.map(\.path), ["DCIM/100MEDIA/escape.JPG"])
    }

    func testScanSkipsSymbolicLinkedDirectoryWithoutDescendingIntoTarget() throws {
        try createFile(path: "DCIM/100MEDIA/IMG_0001.JPG", bytes: 10)

        let externalRoot = try makeExternalDirectory()
        let outsideDir = externalRoot.appendingPathComponent("outside-dir", isDirectory: true)
        try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)
        FileManager.default.createFile(
            atPath: outsideDir.appendingPathComponent("secret.JPG").path,
            contents: Data(repeating: 0x41, count: 12)
        )

        let symlinkURL = tempRoot.appendingPathComponent("DCIM/linkdir", isDirectory: true)
        try FileManager.default.createDirectory(
            at: symlinkURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try FileManager.default.createSymbolicLink(
            atPath: symlinkURL.path,
            withDestinationPath: outsideDir.path
        )

        let summary = try SourceScanner().scan(sourceRoot: tempRoot)

        XCTAssertEqual(summary.candidates.map(\.relativePath), ["DCIM/100MEDIA/IMG_0001.JPG"])
        XCTAssertFalse(summary.candidates.contains { $0.relativePath.contains("linkdir") })
        XCTAssertFalse(summary.candidates.contains { $0.absolutePath.contains("outside-dir") })
        XCTAssertTrue(summary.errors.isEmpty)

        let symlinkWarnings = summary.warnings.filter { $0.category == .symbolicLinkSkipped }
        XCTAssertEqual(symlinkWarnings.map(\.path), ["DCIM/linkdir"])
    }

    func testScanCanForceMissingCaptureDateForSelectedRelativePaths() throws {
        try createFile(path: "DCIM/100MEDIA/IMG_FORCE.JPG", bytes: 10)
        try createFile(path: "DCIM/100MEDIA/IMG_KEEP.JPG", bytes: 10)
        try createFile(path: "PRIVATE/FORCE.MP4", bytes: 10)

        let scanner = SourceScanner(
            photoMetadataExtractor: StubPhotoMetadataExtractor(
                metadataByFilename: [
                    "IMG_FORCE.JPG": PhotoMetadata(
                        captureDateTime: Date(timeIntervalSince1970: 1_700_000_000),
                        captureDateSource: .dateTimeOriginal,
                        cameraMake: "Canon",
                        cameraModel: "EOS R5",
                        cameraSerial: "111"
                    ),
                    "IMG_KEEP.JPG": PhotoMetadata(
                        captureDateTime: Date(timeIntervalSince1970: 1_701_000_000),
                        captureDateSource: .dateTimeOriginal,
                        cameraMake: "Sony",
                        cameraModel: "A7IV",
                        cameraSerial: "222"
                    ),
                ]
            ),
            videoMetadataExtractor: StubVideoMetadataExtractor(
                metadataByFilename: [
                    "FORCE.MP4": VideoMetadata(
                        captureDateTime: Date(timeIntervalSince1970: 1_702_000_000),
                        captureDateSource: .creationTime,
                        usedFallback: false,
                        cameraMake: "Sony",
                        cameraModel: "FX3",
                        cameraSerial: "333"
                    ),
                ]
            ),
            forcedMissingCaptureDateRelativePaths: [
                "DCIM/100MEDIA/IMG_FORCE.JPG",
                "PRIVATE/FORCE.MP4",
            ]
        )

        let summary = try scanner.scan(sourceRoot: tempRoot)
        let candidatesByPath = Dictionary(uniqueKeysWithValues: summary.candidates.map { ($0.relativePath, $0) })

        let forcedPhoto = try XCTUnwrap(candidatesByPath["DCIM/100MEDIA/IMG_FORCE.JPG"])
        let forcedPhotoMetadata = try XCTUnwrap(forcedPhoto.photoMetadata)
        XCTAssertNil(forcedPhotoMetadata.captureDateTime)
        XCTAssertEqual(forcedPhotoMetadata.captureDateSource, .missing)
        XCTAssertEqual(forcedPhotoMetadata.planBucket, "_unsorted")

        let forcedVideo = try XCTUnwrap(candidatesByPath["PRIVATE/FORCE.MP4"])
        XCTAssertNil(forcedVideo.videoMetadata)

        let keptPhoto = try XCTUnwrap(candidatesByPath["DCIM/100MEDIA/IMG_KEEP.JPG"])
        let keptPhotoMetadata = try XCTUnwrap(keptPhoto.photoMetadata)
        XCTAssertEqual(keptPhotoMetadata.captureDateSource, .dateTimeOriginal)
        XCTAssertEqual(keptPhotoMetadata.planBucket, "dated")
    }

    func testScanThrowsCancelledImmediatelyWhenFlagStartsTrue() throws {
        try createFile(path: "DCIM/100MEDIA/IMG_0001.JPG", bytes: 10)
        let extractor = CountingPhotoMetadataExtractor()

        XCTAssertThrowsError(
            try SourceScanner(photoMetadataExtractor: extractor).scan(
                sourceRoot: tempRoot,
                shouldCancel: { true }
            )
        ) { error in
            XCTAssertEqual(error as? SourceScannerError, .cancelled)
        }
        XCTAssertEqual(extractor.callCount, 0)
    }

    func testScanStopsAtNextEntryWhenCancelledMidScan() throws {
        let totalFiles = 25
        for index in 1...totalFiles {
            try createFile(path: String(format: "DCIM/100MEDIA/IMG_%04d.JPG", index), bytes: 16)
        }

        let cancelThreshold = 3
        let extractor = CountingPhotoMetadataExtractor()
        XCTAssertThrowsError(
            try SourceScanner(photoMetadataExtractor: extractor).scan(
                sourceRoot: tempRoot,
                shouldCancel: { extractor.callCount >= cancelThreshold }
            )
        ) { error in
            XCTAssertEqual(error as? SourceScannerError, .cancelled)
        }
        XCTAssertEqual(extractor.callCount, cancelThreshold)
        XCTAssertLessThan(extractor.callCount, totalFiles)
    }

    func testScanReusesInjectedCameraLabelerForSummaryAssessmentInSortedOrder() throws {
        // Insert unsorted filenames so we also prove rawModelCode uses sorted candidate order.
        try createFile(path: "DCIM/100/IMG_Z.JPG", bytes: 16)
        try createFile(path: "DCIM/100/IMG_A.JPG", bytes: 16)

        let photoExtractor = StubPhotoMetadataExtractor(metadataByFilename: [
            "IMG_Z.JPG": PhotoMetadata(
                captureDateTime: Date(timeIntervalSince1970: 1_700_000_000),
                captureDateSource: .dateTimeOriginal,
                cameraMake: "Sony",
                cameraModel: "ILCE-7M4",
                cameraSerial: nil
            ),
            "IMG_A.JPG": PhotoMetadata(
                captureDateTime: Date(timeIntervalSince1970: 1_700_000_010),
                captureDateSource: .dateTimeOriginal,
                cameraMake: "Sony",
                cameraModel: "ILCE 7M4",
                cameraSerial: nil
            ),
        ])

        let customRule = MapKnownModelCodeToProductNameRule(modelCodeMap: ["ILCE-7M4": "Sony A7 IV"])
        let customLabeler = CameraLabeler(
            identityNormalizer: CameraIdentityLabelNormalizer(
                ruleRegistry: CameraModelLabelRuleRegistry(rules: [customRule])
            )
        )

        let summary = try SourceScanner(
            photoMetadataExtractor: photoExtractor,
            cameraLabeler: customLabeler
        ).scan(sourceRoot: tempRoot)

        // If ScanSummary had re-inferred with a fresh default CameraLabeler(), these labels would split.
        let entriesByLabel = Dictionary(uniqueKeysWithValues: summary.cameraAssessment.distribution.map { ($0.cameraLabel, $0) })
        XCTAssertEqual(entriesByLabel["sony-a7-iv"]?.fileCount, 1)
        XCTAssertEqual(entriesByLabel["sony-a7-iv"]?.rawModelCode, "ILCE-7M4")
        XCTAssertEqual(entriesByLabel["ilce-7m4"]?.fileCount, 1)
        XCTAssertEqual(entriesByLabel["ilce-7m4"]?.rawModelCode, "ILCE 7M4")

        // Verify sorted-order rawModelCode selection when two files share a label.
        let sharingLabeler = CameraLabeler(
            identityNormalizer: CameraIdentityLabelNormalizer(
                ruleRegistry: CameraModelLabelRuleRegistry(rules: [
                    MapKnownModelCodeToProductNameRule(modelCodeMap: [
                        "ILCE-7M4": "Alpha 7 IV",
                        "ILCE 7M4": "Alpha 7 IV",
                    ]),
                ])
            )
        )
        let sharedSummary = try SourceScanner(
            photoMetadataExtractor: photoExtractor,
            cameraLabeler: sharingLabeler
        ).scan(sourceRoot: tempRoot)
        let sharedEntry = try XCTUnwrap(sharedSummary.cameraAssessment.distribution.first)
        XCTAssertEqual(sharedEntry.cameraLabel, "alpha-7-iv")
        XCTAssertEqual(sharedEntry.fileCount, 2)
        // IMG_A.JPG sorts before IMG_Z.JPG.
        XCTAssertEqual(sharedEntry.rawModelCode, "ILCE 7M4")
        XCTAssertEqual(sharedEntry.rawModelCodes, ["ILCE 7M4", "ILCE-7M4"])
    }

    func testScanVideoSidecarFallbackListsDirectoryOnceAcrossMultipleClips() throws {
        let clipDir = tempRoot.appendingPathComponent("PRIVATE", isDirectory: true)
        try FileManager.default.createDirectory(at: clipDir, withIntermediateDirectories: true)

        let stubMP4 = Data([0x00, 0x00, 0x00, 0x18]) + Data("ftypisom".utf8) + Data(repeating: 0, count: 64)
        let xmp = """
        <?xpacket begin="" id="W5M0MpCehiHzreSzNTczkc9d"?>
        <x:xmpmeta><rdf:RDF><rdf:Description tiff:Make="DJI" tiff:Model="DJI Osmo Action 4" xmp:CreateDate="2026-07-16T12:34:56Z"/></rdf:RDF></x:xmpmeta>
        """

        for index in 1...4 {
            let stem = String(format: "CLIP_%02d", index)
            try stubMP4.write(to: clipDir.appendingPathComponent("\(stem).MP4"))
            try Data(xmp.utf8).write(to: clipDir.appendingPathComponent("\(stem).XMP"))
        }

        let countingFM = DirectoryListingCountingFileManager()
        let summary = try SourceScanner(fileManager: countingFM).scan(sourceRoot: tempRoot)

        XCTAssertEqual(summary.videoCount, 4)
        let listCount = countingFM.listingCount(for: clipDir)
        XCTAssertEqual(listCount, 1, "Expected PRIVATE directory to be listed once, got \(listCount)")
    }

    private func makeExternalDirectory() throws -> URL {
        let external = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("fyluro-tests-external-\(UUID().uuidString.lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(at: external, withIntermediateDirectories: true)
        externalDirectories.append(external)
        return external
    }

    @discardableResult
    private func createFile(path: String, bytes: Int) throws -> URL {
        let fileURL = tempRoot.appendingPathComponent(path, isDirectory: false)
        let dirURL = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)

        let data = Data(repeating: 0x41, count: bytes)
        FileManager.default.createFile(atPath: fileURL.path, contents: data)
        return fileURL
    }
}

private struct StubPhotoMetadataExtractor: PhotoMetadataExtracting {
    let metadataByFilename: [String: PhotoMetadata]

    func extract(from fileURL: URL) -> PhotoMetadata {
        metadataByFilename[fileURL.lastPathComponent] ?? PhotoMetadata(
            captureDateTime: nil,
            captureDateSource: .missing,
            cameraMake: nil,
            cameraModel: nil,
            cameraSerial: nil
        )
    }
}

private struct StubVideoMetadataExtractor: VideoMetadataExtracting {
    let metadataByFilename: [String: VideoMetadata]

    func extract(from fileURL: URL, fallbackMtime: Date) -> VideoMetadata {
        metadataByFilename[fileURL.lastPathComponent] ?? VideoMetadata(
            captureDateTime: fallbackMtime,
            captureDateSource: .mtimeFallback,
            usedFallback: true
        )
    }
}

private final class CountingPhotoMetadataExtractor: PhotoMetadataExtracting {
    private(set) var callCount = 0

    func extract(from fileURL: URL) -> PhotoMetadata {
        callCount += 1
        return PhotoMetadata(
            captureDateTime: nil,
            captureDateSource: .missing,
            cameraMake: nil,
            cameraModel: nil,
            cameraSerial: nil
        )
    }
}

private final class CountingVideoMetadataExtractor: VideoMetadataExtracting {
    private(set) var callCount = 0

    func extract(from fileURL: URL, fallbackMtime: Date) -> VideoMetadata {
        callCount += 1
        return VideoMetadata(
            captureDateTime: fallbackMtime.addingTimeInterval(10),
            captureDateSource: .creationTime,
            usedFallback: false,
            cameraMake: "Sony",
            cameraModel: "FX3",
            cameraSerial: "12345678"
        )
    }
}

private final class DirectoryListingCountingFileManager: FileManager {
    private let lock = NSLock()
    private var countsByPath: [String: Int] = [:]

    func listingCount(for directoryURL: URL) -> Int {
        let key = directoryURL.standardizedFileURL.path
        lock.lock()
        defer { lock.unlock() }
        return countsByPath[key] ?? 0
    }

    override func contentsOfDirectory(
        at url: URL,
        includingPropertiesForKeys keys: [URLResourceKey]?,
        options mask: FileManager.DirectoryEnumerationOptions = []
    ) throws -> [URL] {
        let key = url.standardizedFileURL.path
        lock.lock()
        countsByPath[key, default: 0] += 1
        lock.unlock()
        return try super.contentsOfDirectory(at: url, includingPropertiesForKeys: keys, options: mask)
    }
}
