import Foundation
import FyluroCore
import FyluroEngine
import XCTest
@testable import fyluroLauncher

final class LauncherAppE2ECustomTemplateTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("fyluro-e2e-custom-template-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
        try super.tearDownWithError()
    }

    private func makeSourceFixture(named name: String) throws -> (sourceURL: URL, manifest: [String: Data]) {
        let sourceURL = tempRoot.appendingPathComponent(name, isDirectory: true)
        let captureDate = Date(timeIntervalSince1970: 1_779_969_600) // 2026-05-28T12:00:00Z
        let files: [String: Data] = [
            "DCIM/E2E_RAW.CR3": Data("custom-template-raw-bytes\n".utf8),
            "DCIM/E2E_STD.JPG": Data("custom-template-jpeg-bytes\n".utf8),
            "PRIVATE/E2E_KNOWN.MP4": Data("custom-template-video-bytes\n".utf8),
            "PRIVATE/E2E_KNOWNM01.XML": Data(
                "<NonRealTimeMeta><CreationDate value=\"2026-05-28T12:00:00+00:00\"/><Device manufacturer=\"Sony\" modelName=\"ILCE-7CM2\" serialNo=\"4294967295\"/></NonRealTimeMeta>\n".utf8
            ),
            "AUDIO/REC001.WAV": Data("custom-template-audio-bytes\n".utf8),
            "DCIM/E2E_UNSORTED.JPG": Data("custom-template-unsorted-bytes\n".utf8),
        ]

        for (relativePath, data) in files {
            let fileURL = sourceURL.appendingPathComponent(relativePath, isDirectory: false)
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: fileURL)
            try FileManager.default.setAttributes([.modificationDate: captureDate], ofItemAtPath: fileURL.path)
        }
        return (sourceURL, files)
    }

    private func readReceiptEvents(at receiptPath: String) throws -> [[String: Any]] {
        let raw = try Data(contentsOf: URL(fileURLWithPath: receiptPath))
        let lines = String(decoding: raw, as: UTF8.self).split(separator: "\n")
        return try lines.compactMap {
            try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
        }
    }

    @MainActor
    private func waitUntilMain(timeout: TimeInterval = 20.0, _ predicate: @escaping () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !predicate() && Date() < deadline {
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTAssertTrue(predicate(), "Timed out waiting for condition after \(timeout)s")
    }

    @MainActor
    func testCustomTemplatePlannedTreeCanonicalReceiptRerunAndCrossMacRecovery() async throws {
        let (sourceURL, sourceFiles) = try makeSourceFixture(named: "source-custom")
        let destURL = tempRoot.appendingPathComponent("dest-custom", isDirectory: true)
        try FileManager.default.createDirectory(at: destURL, withIntermediateDirectories: true)

        let customTemplate = try FolderTemplate(canonicalString: "{YYYY}/{YYYY}-{MM}-{DD}/{camera_model}/{media_type}/{raw_split}")
        let customConfig = LauncherPathSchemeConfiguration(template: customTemplate)
        let customScheme = ImportPathScheme(template: customTemplate)

        let cacheURL = tempRoot.appendingPathComponent("custom-cache.plist", isDirectory: false)
        let pathSchemeStore = LauncherPathSchemeSettingsStore(
            pathSchemeRemembering: StubLauncherPathSchemeRemembering(initialConfiguration: customConfig)
        )
        let suiteName = "LauncherAppE2ECustomTemplateTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let viewModel = LauncherViewModel(
            sourceDefaulting: StubLauncherSourceDefaulting(path: nil),
            destinationRemembering: StubLauncherDestinationRemembering(initialPath: nil),
            destinationDefaulting: StubLauncherDestinationDefaulting(path: nil),
            pathSchemeSettingsStore: pathSchemeStore,
            destinationPathSchemeCache: LauncherDestinationPathSchemePlistCache(fileURL: cacheURL),
            filmModeRemembering: LauncherFilmModeMemory(userDefaults: defaults),
            cameraLabelsPreference: StubCameraLabelsPreference(isEnabled: false),
            bookmarkStore: LauncherSecurityScopedBookmarkStore(userDefaults: defaults),
            userDefaults: defaults,
            workspaceNotificationCenter: NotificationCenter(),
            ingestRunnerFactory: { request, metadataCache in
                var env = ProcessInfo.processInfo.environment
                env["FYLURO_TEST_FORCE_MISSING_CAPTURE_DATE_RELATIVE_PATHS"] = "DCIM/E2E_UNSORTED.JPG"
                return IngestSession.begin(
                    request: request,
                    logger: nil,
                    faultInjection: .fromEnvironment(env),
                    previewMetadataCache: metadataCache
                )
            }
        )
        viewModel.hasPreparedLaunchDefaults = true
        viewModel.sourcePath = sourceURL.path
        viewModel.destinationPath = destURL.path

        try await waitUntilMain { viewModel.isImportReady && viewModel.lastPreviewPreparation != nil }

        // Expand planned folder tree before starting the run.
        viewModel.togglePlannedFolderTree()
        try await waitUntilMain {
            if case .ready = viewModel.plannedFolderTreeState {
                return true
            }
            return false
        }
        guard case let .ready(initialTree) = viewModel.plannedFolderTreeState else {
            return XCTFail("Expected ready planned folder tree")
        }
        XCTAssertEqual(initialTree.totalFileCount, 6)
        XCTAssertEqual(initialTree.existingMatchCount, 0)
        XCTAssertEqual(initialTree.renamedCount, 0)

        // Run 1 with custom template.
        viewModel.startIngest()
        try await waitUntilMain(timeout: 30) {
            (viewModel.uiState == .success || viewModel.uiState == .failure) && !viewModel.isRunning
        }
        XCTAssertEqual(viewModel.uiState, .success)

        let events = try readReceiptEvents(at: viewModel.receiptPath)
        let sessionStarted = try XCTUnwrap(events.first(where: { $0["event_type"] as? String == "SESSION_STARTED" })?["data"] as? [String: Any])
        let summaryData = try XCTUnwrap(events.first(where: { $0["event_type"] as? String == "SUMMARY" })?["data"] as? [String: Any])
        XCTAssertEqual(sessionStarted["path_scheme"] as? String, customScheme.receiptPathSchemeString)
        XCTAssertEqual(summaryData["path_scheme"] as? String, customScheme.receiptPathSchemeString)

        let touchedPaths = try XCTUnwrap(summaryData["touched_paths"] as? [String: Any])
        let writtenFinal = try XCTUnwrap(touchedPaths["written_final_files"] as? [String])
        XCTAssertTrue(writtenFinal.contains(where: { $0.hasSuffix("/2026/2026-05-28/unknown-camera/Photos/RAW/E2E_RAW.CR3") }))
        XCTAssertTrue(writtenFinal.contains(where: { $0.hasSuffix("/2026/2026-05-28/unknown-camera/Photos/Non-RAW/E2E_STD.JPG") }))
        XCTAssertTrue(writtenFinal.contains(where: { $0.hasSuffix("/2026/2026-05-28/ilce-7cm2/Videos/E2E_KNOWN.MP4") }))
        XCTAssertTrue(writtenFinal.contains(where: { $0.hasSuffix("/2026/2026-05-28/ilce-7cm2/Videos/E2E_KNOWNM01.XML") }))
        XCTAssertTrue(writtenFinal.contains(where: { $0.hasSuffix("/2026/2026-05-28/audio/REC001.WAV") }))
        XCTAssertTrue(writtenFinal.contains(where: { $0.hasSuffix("/_unsorted/unknown-camera/Photos/Non-RAW/E2E_UNSORTED.JPG") }))

        // Confirm source card bytes remain untouched (I-1).
        for (relativePath, expectedData) in sourceFiles {
            let actual = try Data(contentsOf: sourceURL.appendingPathComponent(relativePath))
            XCTAssertEqual(actual, expectedData)
        }

        // Cross-Mac recovery: switch Settings to default v1 scheme, return to setup -> mismatch detected.
        viewModel.pathSchemeSettingsStore.applyTemplate(ImportPathScheme.default.template)
        viewModel.returnToSetup()
        try await waitUntilMain {
            if case .mismatch = viewModel.destinationPathSchemeState {
                return true
            }
            return false
        }
        XCTAssertFalse(viewModel.isImportReady)

        viewModel.acceptArchivePathSchemeForCurrentRun()
        XCTAssertTrue(viewModel.isImportReady)
        XCTAssertEqual(pathSchemeStore.appliedConfiguration, .default)

        // Rerun using the archive's custom scheme -> idempotent rerun (I-2).
        viewModel.startIngest()
        try await waitUntilMain(timeout: 30) {
            (viewModel.uiState == .success || viewModel.uiState == .failure) && !viewModel.isRunning
        }
        XCTAssertEqual(viewModel.uiState, .success)
        XCTAssertTrue(viewModel.isIdempotentRerun)
        XCTAssertEqual(viewModel.committedOutcomeCount, 0)
        XCTAssertEqual(viewModel.duplicateNotCopiedOutcomeCount, 6)
        XCTAssertEqual(pathSchemeStore.appliedConfiguration, .default)
    }

    @MainActor
    func testFilmModeWithDayTemplateShowsNoticeAndCommitsUnderDay01() async throws {
        let sourceURL = tempRoot.appendingPathComponent("source-film", isDirectory: true)
        let destURL = tempRoot.appendingPathComponent("dest-film", isDirectory: true)
        try FileManager.default.createDirectory(at: destURL, withIntermediateDirectories: true)

        let photoURL = sourceURL.appendingPathComponent("DCIM/FILM001.JPG")
        try FileManager.default.createDirectory(at: photoURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("film-scan-bytes\n".utf8).write(to: photoURL)

        let dayTemplate = try FolderTemplate(canonicalString: "{YYYY}/{YYYY}-{MM}-{DD}/{camera_model}/{media_type}")
        let pathSchemeStore = LauncherPathSchemeSettingsStore(
            pathSchemeRemembering: StubLauncherPathSchemeRemembering(
                initialConfiguration: LauncherPathSchemeConfiguration(template: dayTemplate)
            )
        )
        let suiteName = "LauncherAppE2EFilmDayTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let viewModel = LauncherViewModel(
            sourceDefaulting: StubLauncherSourceDefaulting(path: nil),
            destinationRemembering: StubLauncherDestinationRemembering(initialPath: nil),
            destinationDefaulting: StubLauncherDestinationDefaulting(path: nil),
            pathSchemeSettingsStore: pathSchemeStore,
            destinationPathSchemeCache: LauncherDestinationPathSchemePlistCache(
                fileURL: tempRoot.appendingPathComponent("film-cache.plist")
            ),
            filmModeRemembering: LauncherFilmModeMemory(userDefaults: defaults),
            cameraLabelsPreference: StubCameraLabelsPreference(isEnabled: false),
            bookmarkStore: LauncherSecurityScopedBookmarkStore(userDefaults: defaults),
            userDefaults: defaults,
            workspaceNotificationCenter: NotificationCenter()
        )
        viewModel.hasPreparedLaunchDefaults = true
        viewModel.filmModeState = .enabled(
            FilmModeOverride(year: 2026, month: 5, camera: "Pentax K1000", filmStock: "Portra 400", iso: 400, creator: nil, copyright: nil)
        )
        viewModel.sourcePath = sourceURL.path
        viewModel.destinationPath = destURL.path

        try await waitUntilMain { viewModel.isImportReady }
        XCTAssertNotNil(viewModel.filmModeDayTokenNoticeText)

        viewModel.startIngest()
        try await waitUntilMain(timeout: 30) {
            (viewModel.uiState == .success || viewModel.uiState == .failure) && !viewModel.isRunning
        }
        XCTAssertEqual(viewModel.uiState, .success)

        let events = try readReceiptEvents(at: viewModel.receiptPath)
        let summaryData = try XCTUnwrap(events.first(where: { $0["event_type"] as? String == "SUMMARY" })?["data"] as? [String: Any])
        let touchedPaths = try XCTUnwrap(summaryData["touched_paths"] as? [String: Any])
        let writtenFinal = try XCTUnwrap(touchedPaths["written_final_files"] as? [String])
        XCTAssertTrue(writtenFinal.contains(where: { $0.hasSuffix("/2026/2026-05-01/pentax-k1000/Photos/FILM001.JPG") }))
    }
}
