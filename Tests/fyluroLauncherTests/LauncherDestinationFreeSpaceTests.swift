import Foundation
import FyluroCore
import FyluroEngine
import XCTest
@testable import fyluroLauncher

@MainActor
final class LauncherDestinationFreeSpaceTests: XCTestCase {
    func testValidDestinationShowsFreeSpaceWhenSourceIsEmptyAndClearsWhenDestinationCleared() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("fyluro-dest-space-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let suiteName = "LauncherDestinationFreeSpaceTests.\(UUID().uuidString)"
        let isolatedDefaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { isolatedDefaults.removePersistentDomain(forName: suiteName) }

        let viewModel = LauncherViewModel(
            sourceDefaulting: StubLauncherSourceDefaulting(path: nil),
            destinationRemembering: LauncherDestinationMemory(userDefaults: isolatedDefaults),
            destinationDefaulting: StubLauncherDestinationDefaulting(path: nil),
            pathSchemeSettingsStore: LauncherPathSchemeSettingsStore(
                pathSchemeRemembering: LauncherPathSchemeMemory(userDefaults: isolatedDefaults)
            ),
            filmModeRemembering: LauncherFilmModeMemory(userDefaults: isolatedDefaults),
            cameraLabelsPreference: LauncherCameraLabelsPreference(userDefaults: isolatedDefaults),
            bookmarkStore: LauncherSecurityScopedBookmarkStore(userDefaults: isolatedDefaults),
            workspaceNotificationCenter: NotificationCenter()
        )
        XCTAssertTrue(viewModel.sourcePath.isEmpty)
        XCTAssertNil(viewModel.destinationFreeSpaceRowText)

        viewModel.destinationPath = tempDir.path

        let deadline = Date().addingTimeInterval(2.0)
        while viewModel.destinationFreeSpaceRowText == nil && Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }

        let freeSpaceText = try XCTUnwrap(viewModel.destinationFreeSpaceRowText)
        XCTAssertTrue(freeSpaceText.hasSuffix(" free"), "Expected free space suffix, got: \(freeSpaceText)")
        XCTAssertNotEqual(freeSpaceText, "Zero KB free")
        if case .sufficient(let availableBytes) = viewModel.destinationSpaceCheck {
            XCTAssertGreaterThan(availableBytes, 0)
        } else {
            XCTFail("Expected .sufficient destinationSpaceCheck, got: \(String(describing: viewModel.destinationSpaceCheck))")
        }
        XCTAssertFalse(viewModel.isDestinationSpaceBlocking)
        XCTAssertNil(viewModel.destinationSpaceWarningText)

        viewModel.destinationPath = ""
        XCTAssertNil(viewModel.destinationFreeSpaceRowText)
    }

    func testSetupSpaceEstimateExcludesExistingSameSizeFilesAndRefreshesOnSchemeAndFilmMode() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("fyluro-dest-space-est-\(UUID().uuidString)", isDirectory: true)
        let sourceDir = tempDir.appendingPathComponent("card", isDirectory: true)
        let destDir = tempDir.appendingPathComponent("dest", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .autoupdatingCurrent
        let captureDate = calendar.date(from: DateComponents(year: 2026, month: 5, day: 28, hour: 12))!

        let existingJPEG = Data(repeating: 0x11, count: 1_000)
        let newJPEG = Data(repeating: 0x22, count: 400)
        let sourceExistingURL = sourceDir.appendingPathComponent("DCIM/EXISTING.JPG")
        let sourceNewURL = sourceDir.appendingPathComponent("DCIM/NEW.JPG")
        try FileManager.default.createDirectory(at: sourceExistingURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try existingJPEG.write(to: sourceExistingURL)
        try newJPEG.write(to: sourceNewURL)

        let destLeaf = destDir.appendingPathComponent("2026/202605/ilce-7m4/Photos", isDirectory: true)
        try FileManager.default.createDirectory(at: destLeaf, withIntermediateDirectories: true)
        try existingJPEG.write(to: destLeaf.appendingPathComponent("EXISTING.JPG"))

        let candidates = [
            MediaCandidate(
                absolutePath: sourceExistingURL.path,
                relativePath: "DCIM/EXISTING.JPG",
                mediaType: .photo,
                sizeBytes: Int64(existingJPEG.count),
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
                absolutePath: sourceNewURL.path,
                relativePath: "DCIM/NEW.JPG",
                mediaType: .photo,
                sizeBytes: Int64(newJPEG.count),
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
                photoCount: 2,
                videoCount: 0,
                audioCount: 0,
                photoBytes: 1_400,
                videoBytes: 0,
                audioBytes: 0,
                filesInTypicalLocations: 2,
                filesOutsideTypicalLocations: 0,
                errors: [],
                warnings: []
            ),
            cameraInferenceByPath: inferences,
            plan: nil
        )

        let defaultInspection = DestinationPreviewInspector.inspect(
            preparation: preparation,
            destinationURL: destDir,
            pathScheme: .default,
            useCameraCatalog: false,
            filmModeOverride: nil
        )
        XCTAssertEqual(defaultInspection.estimatedNewBytes, 400)
        XCTAssertEqual(defaultInspection.estimatedExistingBytes, 1_000)

        let altTemplate = try FolderTemplate(canonicalString: "{YYYY}/{YYYY}-{MM}-{DD}/{camera_model}/{media_type}")
        let altInspection = DestinationPreviewInspector.inspect(
            preparation: preparation,
            destinationURL: destDir,
            pathScheme: ImportPathScheme(template: altTemplate),
            useCameraCatalog: false,
            filmModeOverride: nil
        )
        XCTAssertEqual(altInspection.estimatedNewBytes, 1_400)
        XCTAssertEqual(altInspection.estimatedExistingBytes, 0)

        let suiteName = "LauncherDestinationFreeSpaceTests.refresh.\(UUID().uuidString)"
        let isolatedDefaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { isolatedDefaults.removePersistentDomain(forName: suiteName) }

        let viewModel = LauncherViewModel(
            sourceDefaulting: StubLauncherSourceDefaulting(path: nil),
            destinationRemembering: LauncherDestinationMemory(userDefaults: isolatedDefaults),
            destinationDefaulting: StubLauncherDestinationDefaulting(path: nil),
            pathSchemeSettingsStore: LauncherPathSchemeSettingsStore(
                pathSchemeRemembering: LauncherPathSchemeMemory(userDefaults: isolatedDefaults)
            ),
            filmModeRemembering: LauncherFilmModeMemory(userDefaults: isolatedDefaults),
            cameraLabelsPreference: StubCameraLabelsPreference(isEnabled: false),
            bookmarkStore: LauncherSecurityScopedBookmarkStore(userDefaults: isolatedDefaults),
            workspaceNotificationCenter: NotificationCenter()
        )
        viewModel.hasPreparedLaunchDefaults = true
        viewModel.sourcePath = sourceDir.path
        viewModel.destinationPath = destDir.path
        LauncherHIGTestHarness.cancelBackgroundTasks(on: viewModel)
        viewModel.lastPreviewPreparation = preparation
        viewModel.sourceScanState = .ready(LauncherSourceScopeSummary(preparation: preparation))

        viewModel.pathSchemeSettingsStore.applyTemplate(altTemplate)
        let deadline = Date().addingTimeInterval(1.0)
        while viewModel.destinationSpaceCheckTask == nil && Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertNotNil(viewModel.destinationSpaceCheckTask)

        viewModel.destinationSpaceCheckTask?.cancel()
        viewModel.destinationSpaceCheckTask = nil
        viewModel.filmModeState = .enabled(
            FilmModeOverride(year: 2026, month: 5, camera: "Leica M6", filmStock: nil, iso: nil, creator: nil, copyright: nil)
        )
        XCTAssertNotNil(viewModel.destinationSpaceCheckTask)
        LauncherHIGTestHarness.cancelBackgroundTasks(on: viewModel)
    }
}
