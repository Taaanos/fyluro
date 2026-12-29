import Foundation
import FyluroCore
import FyluroEngine
import XCTest
@testable import fyluroLauncher

final class LauncherPlannedFolderTreeTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("fyluro-planned-tree-tests-\(UUID().uuidString)", isDirectory: true)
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

    private func relativeFilePaths(in tree: LauncherPlannedFolderTree) -> [String] {
        var folderStack: [String] = []
        var paths: [String] = []
        for row in tree.rows {
            while folderStack.count > row.depth {
                folderStack.removeLast()
            }
            switch row.kind {
            case .folder:
                folderStack.append(row.name)
            case .file:
                let components = folderStack + [row.name]
                paths.append(components.joined(separator: "/"))
            case .overflow:
                continue
            }
        }
        return paths
    }

    func testCustomTemplateCountsBytesCollapseSidecarAudioAndUnsorted() throws {
        let sourceRoot = tempRoot.appendingPathComponent("card", isDirectory: true)
        let destRoot = tempRoot.appendingPathComponent("dest", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destRoot, withIntermediateDirectories: true)

        let captureDate = makeDate(year: 2026, month: 5, day: 28)
        let rawURL = sourceRoot.appendingPathComponent("DCIM/DSC0001.ARW")
        let jpegURL = sourceRoot.appendingPathComponent("DCIM/DSC0002.JPG")
        let videoURL = sourceRoot.appendingPathComponent("PRIVATE/C0001.MP4")
        let sidecarURL = sourceRoot.appendingPathComponent("PRIVATE/C0001M01.XML")
        let audioURL = sourceRoot.appendingPathComponent("AUDIO/REC001.WAV")
        let undatedURL = sourceRoot.appendingPathComponent("DCIM/SCAN0001.JPG")

        let rawData = Data(repeating: 0x01, count: 120)
        let jpegData = Data(repeating: 0x02, count: 80)
        let videoData = Data(repeating: 0x03, count: 200)
        let sidecarData = Data(repeating: 0x04, count: 25)
        let audioData = Data(repeating: 0x05, count: 150)
        let undatedData = Data(repeating: 0x06, count: 60)

        try writeFile(at: rawURL, contents: rawData)
        try writeFile(at: jpegURL, contents: jpegData)
        try writeFile(at: videoURL, contents: videoData)
        try writeFile(at: sidecarURL, contents: sidecarData)
        try writeFile(at: audioURL, contents: audioData)
        try writeFile(at: undatedURL, contents: undatedData)

        let candidates: [MediaCandidate] = [
            MediaCandidate(
                absolutePath: rawURL.path,
                relativePath: "DCIM/DSC0001.ARW",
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
            MediaCandidate(
                absolutePath: jpegURL.path,
                relativePath: "DCIM/DSC0002.JPG",
                mediaType: .photo,
                sizeBytes: Int64(jpegData.count),
                mtime: captureDate,
                photoMetadata: PhotoMetadata(
                    captureDateTime: captureDate,
                    captureDateSource: .dateTimeOriginal,
                    cameraMake: "Sony",
                    cameraModel: "ILCE-7M4",
                    cameraSerial: nil
                )
            ),
            MediaCandidate(
                absolutePath: videoURL.path,
                relativePath: "PRIVATE/C0001.MP4",
                mediaType: .video,
                sizeBytes: Int64(videoData.count),
                mtime: captureDate,
                videoMetadata: VideoMetadata(
                    captureDateTime: captureDate,
                    captureDateSource: .creationTime,
                    usedFallback: false,
                    cameraMake: "Sony",
                    cameraModel: "ILCE-7M4",
                    cameraSerial: nil
                ),
                sidecars: [
                    MediaSidecar(
                        absolutePath: sidecarURL.path,
                        relativePath: "PRIVATE/C0001M01.XML",
                        sizeBytes: Int64(sidecarData.count),
                        mtime: captureDate,
                        creationDate: captureDate,
                        fileExtension: "xml"
                    ),
                ]
            ),
            MediaCandidate(
                absolutePath: audioURL.path,
                relativePath: "AUDIO/REC001.WAV",
                mediaType: .audio,
                sizeBytes: Int64(audioData.count),
                mtime: captureDate,
                audioMetadata: AudioMetadata(
                    captureDateTime: captureDate,
                    captureDateSource: .creationTime,
                    usedFallback: false
                )
            ),
            MediaCandidate(
                absolutePath: undatedURL.path,
                relativePath: "DCIM/SCAN0001.JPG",
                mediaType: .photo,
                sizeBytes: Int64(undatedData.count),
                mtime: captureDate,
                photoMetadata: PhotoMetadata(
                    captureDateTime: nil,
                    captureDateSource: .missing,
                    cameraMake: "Sony",
                    cameraModel: "ILCE-7M4",
                    cameraSerial: nil
                )
            ),
        ]

        let summary = ScanSummary(
            candidates: candidates,
            photoCount: 3,
            videoCount: 1,
            audioCount: 1,
            photoBytes: Int64(rawData.count + jpegData.count + undatedData.count),
            videoBytes: Int64(videoData.count + sidecarData.count),
            audioBytes: Int64(audioData.count),
            filesInTypicalLocations: 5,
            filesOutsideTypicalLocations: 0,
            errors: [],
            warnings: []
        )
        let labeler = CameraLabeler.forRun(usingUserCatalog: false)
        var inferences: [String: CameraInference] = [:]
        for candidate in candidates {
            inferences[candidate.absolutePath] = labeler.infer(for: candidate)
        }
        let preparation = IngestPreparation(
            scanSummary: summary,
            cameraInferenceByPath: inferences,
            plan: nil
        )

        let template = try FolderTemplate(canonicalString: "{YYYY}/{YYYY}-{MM}-{DD}/{camera_model}/{media_type}/{raw_split}")
        let tree = LauncherPlannedFolderTreeBuilder.build(
            preparation: preparation,
            destinationPath: destRoot.path,
            pathScheme: ImportPathScheme(template: template),
            useCameraCatalog: false,
            filmModeOverride: nil
        )

        XCTAssertEqual(tree.totalFileCount, 6)
        XCTAssertEqual(tree.totalBytes, 635)
        XCTAssertEqual(tree.stageAndCommitCount, 6)
        XCTAssertEqual(tree.renamedCount, 0)
        XCTAssertEqual(tree.existingMatchCount, 0)

        let paths = Set(relativeFilePaths(in: tree))
        XCTAssertTrue(paths.contains("2026/2026-05-28/ilce-7m4/Photos/RAW/DSC0001.ARW"))
        XCTAssertTrue(paths.contains("2026/2026-05-28/ilce-7m4/Photos/Non-RAW/DSC0002.JPG"))
        XCTAssertTrue(paths.contains("2026/2026-05-28/ilce-7m4/Videos/C0001.MP4"))
        XCTAssertTrue(paths.contains("2026/2026-05-28/ilce-7m4/Videos/C0001M01.XML"))
        XCTAssertTrue(paths.contains("2026/2026-05-28/audio/REC001.WAV"))
        XCTAssertTrue(paths.contains("_unsorted/ilce-7m4/Photos/Non-RAW/SCAN0001.JPG"))
    }

    func testDetectsOnDiskDuplicatesAndCollisionRenamesWithoutWriting() throws {
        let sourceRoot = tempRoot.appendingPathComponent("card", isDirectory: true)
        let destRoot = tempRoot.appendingPathComponent("dest", isDirectory: true)
        let captureDate = makeDate(year: 2026, month: 5, day: 28)

        let dupURL = sourceRoot.appendingPathComponent("DCIM/DUP.JPG")
        let conflictURL = sourceRoot.appendingPathComponent("DCIM/CONFLICT.JPG")
        let sameSizeConflictURL = sourceRoot.appendingPathComponent("DCIM/SAMESIZE.JPG")

        let dupData = Data("identical-photo-bytes".utf8)
        let conflictIncomingData = Data("incoming-longer-conflict-bytes".utf8)
        let conflictExistingData = Data("short".utf8)
        let sameSizeIncoming = Data("AAAA-BBBB".utf8)
        let sameSizeExisting = Data("CCCC-DDDD".utf8)

        try writeFile(at: dupURL, contents: dupData)
        try writeFile(at: conflictURL, contents: conflictIncomingData)
        try writeFile(at: sameSizeConflictURL, contents: sameSizeIncoming)

        let leafDir = destRoot.appendingPathComponent("2026/2026-05-28/ilce-7m4/Photos", isDirectory: true)
        try writeFile(at: leafDir.appendingPathComponent("DUP.JPG"), contents: dupData)
        try writeFile(at: leafDir.appendingPathComponent("CONFLICT.JPG"), contents: conflictExistingData)
        try writeFile(at: leafDir.appendingPathComponent("CONFLICT-1.JPG"), contents: Data("other".utf8))
        try writeFile(at: leafDir.appendingPathComponent("SAMESIZE.JPG"), contents: sameSizeExisting)

        let candidates = [
            MediaCandidate(
                absolutePath: dupURL.path,
                relativePath: "DCIM/DUP.JPG",
                mediaType: .photo,
                sizeBytes: Int64(dupData.count),
                mtime: captureDate,
                photoMetadata: PhotoMetadata(
                    captureDateTime: captureDate,
                    captureDateSource: .dateTimeOriginal,
                    cameraMake: "Sony",
                    cameraModel: "ILCE-7M4",
                    cameraSerial: nil
                )
            ),
            MediaCandidate(
                absolutePath: conflictURL.path,
                relativePath: "DCIM/CONFLICT.JPG",
                mediaType: .photo,
                sizeBytes: Int64(conflictIncomingData.count),
                mtime: captureDate,
                photoMetadata: PhotoMetadata(
                    captureDateTime: captureDate,
                    captureDateSource: .dateTimeOriginal,
                    cameraMake: "Sony",
                    cameraModel: "ILCE-7M4",
                    cameraSerial: nil
                )
            ),
            MediaCandidate(
                absolutePath: sameSizeConflictURL.path,
                relativePath: "DCIM/SAMESIZE.JPG",
                mediaType: .photo,
                sizeBytes: Int64(sameSizeIncoming.count),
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

        let labeler = CameraLabeler.forRun(usingUserCatalog: false)
        let inferences = Dictionary(uniqueKeysWithValues: candidates.map { ($0.absolutePath, labeler.infer(for: $0)) })
        let preparation = IngestPreparation(
            scanSummary: ScanSummary(
                candidates: candidates,
                photoCount: 3,
                videoCount: 0,
                audioCount: 0,
                photoBytes: Int64(dupData.count + conflictIncomingData.count + sameSizeIncoming.count),
                videoBytes: 0,
                audioBytes: 0,
                filesInTypicalLocations: 3,
                filesOutsideTypicalLocations: 0,
                errors: [],
                warnings: []
            ),
            cameraInferenceByPath: inferences,
            plan: nil
        )

        let template = try FolderTemplate(canonicalString: "{YYYY}/{YYYY}-{MM}-{DD}/{camera_model}/{media_type}")
        let tree = LauncherPlannedFolderTreeBuilder.build(
            preparation: preparation,
            destinationPath: destRoot.path,
            pathScheme: ImportPathScheme(template: template),
            useCameraCatalog: false,
            filmModeOverride: nil
        )

        // Preview inspects stat() only (no hashing): same-size files show as .existingFile even if bytes differ,
        // while different-size collisions walk the suffix chain to -1/-2 renames.
        XCTAssertEqual(tree.existingMatchCount, 2)
        XCTAssertEqual(tree.renamedCount, 1)
        XCTAssertEqual(tree.stageAndCommitCount, 1)

        XCTAssertNil(LauncherPlannedFolderTreeRow.FileOutcome.new.badgeText)
        XCTAssertEqual(LauncherPlannedFolderTreeRow.FileOutcome.renamed(suffix: 1).badgeText, "-1 rename")
        XCTAssertEqual(LauncherPlannedFolderTreeRow.FileOutcome.renamed(suffix: 2).badgeText, "-2 rename")
        XCTAssertEqual(LauncherPlannedFolderTreeRow.FileOutcome.existingFile.badgeText, "Existing")

        let dupRow = tree.rows.first(where: { $0.name == "DUP.JPG" })
        if case .file(_, _, let outcome)? = dupRow?.kind {
            XCTAssertEqual(outcome, .existingFile)
            XCTAssertEqual(outcome.badgeText, "Existing")
        } else {
            XCTFail("Expected DUP.JPG file row with .existingFile outcome")
        }

        let sameSizeRow = tree.rows.first(where: { $0.name == "SAMESIZE.JPG" })
        if case .file(_, _, let outcome)? = sameSizeRow?.kind {
            XCTAssertEqual(outcome, .existingFile)
            XCTAssertEqual(outcome.badgeText, "Existing")
        } else {
            XCTFail("Expected SAMESIZE.JPG file row with .existingFile outcome (stat-only preview)")
        }

        let conflictRow = tree.rows.first(where: { $0.name == "CONFLICT-2.JPG" })
        XCTAssertNotNil(conflictRow)
        if case .file(_, _, let outcome)? = conflictRow?.kind {
            XCTAssertEqual(outcome, .renamed(suffix: 2))
            XCTAssertEqual(outcome.badgeText, "-2 rename")
        } else {
            XCTFail("Expected CONFLICT-2.JPG file row with renamed(suffix: 2) outcome")
        }

        // Confirm preview wrote nothing to destination (I-9) and left no staging/receipts.
        XCTAssertFalse(FileManager.default.fileExists(atPath: destRoot.appendingPathComponent("_ingest_staging").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: destRoot.appendingPathComponent("_ingest_receipts").path))

        // Confirm Film Mode writable JPEGs never match as existing files (I-4).
        let filmOverride = FilmModeOverride(
            year: 2026,
            month: 5,
            camera: "Leica M6",
            filmStock: nil,
            iso: nil,
            creator: nil,
            copyright: nil
        )
        let filmLeafDir = destRoot.appendingPathComponent("2026/2026-05-01/leica-m6/Photos", isDirectory: true)
        try writeFile(at: filmLeafDir.appendingPathComponent("DUP.JPG"), contents: dupData)

        let filmTree = LauncherPlannedFolderTreeBuilder.build(
            preparation: preparation,
            destinationPath: destRoot.path,
            pathScheme: ImportPathScheme(template: template),
            useCameraCatalog: false,
            filmModeOverride: filmOverride
        )
        XCTAssertEqual(filmTree.existingMatchCount, 0)
        XCTAssertEqual(filmTree.renamedCount, 1)
        let filmPaths = Set(relativeFilePaths(in: filmTree))
        XCTAssertTrue(filmPaths.contains("2026/2026-05-01/leica-m6/Photos/DUP-1.JPG"))
    }

    @MainActor
    func testViewModelFilmModeDayNoticeAndSelectSetupTemplate() async throws {
        let dayTemplate = try FolderTemplate(canonicalString: "{YYYY}/{YYYY}-{MM}-{DD}/{camera_model}/{media_type}")
        let monthTemplate = try FolderTemplate(canonicalString: "{YYYY}/{YYYYMM}/{camera_model}/{media_type}")
        let pathSchemeStore = LauncherPathSchemeSettingsStore(
            pathSchemeRemembering: StubLauncherPathSchemeRemembering(
                initialConfiguration: LauncherPathSchemeConfiguration(template: monthTemplate)
            )
        )
        let suiteName = "LauncherPlannedFolderTreeTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let sourceURL = tempRoot.appendingPathComponent("vm-source", isDirectory: true)
        let destURL = tempRoot.appendingPathComponent("vm-dest", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destURL, withIntermediateDirectories: true)

        let viewModel = LauncherViewModel(
            sourceDefaulting: StubLauncherSourceDefaulting(path: nil),
            destinationRemembering: StubLauncherDestinationRemembering(initialPath: nil),
            destinationDefaulting: StubLauncherDestinationDefaulting(path: nil),
            pathSchemeSettingsStore: pathSchemeStore,
            filmModeRemembering: LauncherFilmModeMemory(userDefaults: defaults),
            cameraLabelsPreference: StubCameraLabelsPreference(isEnabled: false),
            userDefaults: defaults,
            workspaceNotificationCenter: NotificationCenter()
        )
        viewModel.hasPreparedLaunchDefaults = true
        viewModel.sourcePath = sourceURL.path
        viewModel.destinationPath = destURL.path
        LauncherHIGTestHarness.cancelBackgroundTasks(on: viewModel)
        viewModel.sourceScanState = .ready(LauncherHIGTestHarness.makeSampleSummary(photoCount: 2, videoCount: 0))
        viewModel.runState = .ready

        XCTAssertNil(viewModel.filmModeDayTokenNoticeText)

        viewModel.filmModeState = .enabled(
            FilmModeOverride(year: 2026, month: 5, camera: "Nikon FM2", filmStock: nil, iso: nil, creator: nil, copyright: nil)
        )
        XCTAssertNil(viewModel.filmModeDayTokenNoticeText)
        XCTAssertTrue(viewModel.isImportReady)

        viewModel.pathSchemeSettingsStore.applyTemplate(dayTemplate)
        XCTAssertEqual(pathSchemeStore.appliedConfiguration.template, dayTemplate)
        XCTAssertNotNil(viewModel.filmModeDayTokenNoticeText)
        XCTAssertTrue(viewModel.isImportReady)

        viewModel.disableFilmMode()
        XCTAssertNil(viewModel.filmModeDayTokenNoticeText)
    }

    func testGenericPathTreeBuilderAggregatesSortsAndCapsRows() {
        enum Row: Equatable {
            case folder(path: String, depth: Int, count: Int)
            case file(path: String, depth: Int)
            case overflow(folderPath: String, depth: Int, remaining: Int)
        }

        let tree = PathTreeBuilder<Int, Int>(
            initialSummary: { 0 },
            accumulate: { summary, weight in summary += weight }
        )

        tree.insert(components: ["b-folder", "file2.jpg"], payload: 1)
        tree.insert(components: ["b-folder", "file1.jpg"], payload: 1)
        tree.insert(components: ["b-folder", "file3.jpg"], payload: 1)
        tree.insert(components: ["A-folder", "only.jpg"], payload: 1)
        tree.insert(components: ["A-folder", "extra.jpg"], payload: 1)

        let rows: [Row] = tree.flatten(
            maxFilesPerFolder: 2,
            maxTotalFiles: 3,
            makeFolderRow: { folder, depth in
                .folder(path: folder.path, depth: depth, count: folder.summary)
            },
            makeFileRow: { leaf, depth in
                .file(path: leaf.path, depth: depth)
            },
            makeOverflowRow: { folderPath, depth, remaining in
                .overflow(folderPath: folderPath, depth: depth, remaining: remaining)
            }
        )

        XCTAssertEqual(rows, [
            .folder(path: "A-folder", depth: 0, count: 2),
            .file(path: "A-folder/extra.jpg", depth: 1),
            .file(path: "A-folder/only.jpg", depth: 1),
            .folder(path: "b-folder", depth: 0, count: 3),
            .file(path: "b-folder/file1.jpg", depth: 1),
            .overflow(folderPath: "b-folder", depth: 1, remaining: 2),
        ])
    }
}
