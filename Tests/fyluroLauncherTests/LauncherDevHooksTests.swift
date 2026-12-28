import Foundation
import FyluroCore
import FyluroEngine
import XCTest
@testable import fyluroLauncher

@MainActor
final class LauncherDevHooksTests: XCTestCase {
    private func makeIsolatedDefaults() -> (suiteName: String, defaults: UserDefaults) {
        let suiteName = "com.thanosam.fyluro.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        return (suiteName, defaults)
    }

    func testShowThroughputGraphUsesInjectedUserDefaultsSuite() {
        let (suiteName, suiteDefaults) = makeIsolatedDefaults()
        defer { suiteDefaults.removePersistentDomain(forName: suiteName) }

        let key = LauncherViewModel.showThroughputGraphDefaultsKey
        let standardBefore = UserDefaults.standard.object(forKey: key)

        let first = LauncherViewModel(
            sourceDefaulting: StubLauncherSourceDefaulting(path: nil),
            destinationDefaulting: StubLauncherDestinationDefaulting(path: nil),
            userDefaults: suiteDefaults,
            devHooksState: .disabled
        )
        XCTAssertFalse(first.showThroughputGraph)

        first.showThroughputGraph = true
        XCTAssertTrue(suiteDefaults.bool(forKey: key))

        let reloaded = LauncherViewModel(
            sourceDefaulting: StubLauncherSourceDefaulting(path: nil),
            destinationDefaulting: StubLauncherDestinationDefaulting(path: nil),
            userDefaults: suiteDefaults,
            devHooksState: .disabled
        )
        XCTAssertTrue(reloaded.showThroughputGraph)

        let standardAfter = UserDefaults.standard.object(forKey: key)
        XCTAssertEqual(standardBefore as? Bool, standardAfter as? Bool)
    }

    func testInjectedUserDefaultsIsolatesDestinationMemory() {
        let (suiteAName, suiteA) = makeIsolatedDefaults()
        let (suiteBName, suiteB) = makeIsolatedDefaults()
        defer {
            suiteA.removePersistentDomain(forName: suiteAName)
            suiteB.removePersistentDomain(forName: suiteBName)
        }

        let viewModelA = LauncherViewModel(
            sourceDefaulting: StubLauncherSourceDefaulting(path: nil),
            destinationDefaulting: StubLauncherDestinationDefaulting(path: nil),
            userDefaults: suiteA,
            devHooksState: .disabled
        )
        viewModelA.destinationPath = "/tmp/fyluro-dest-a"

        XCTAssertEqual(LauncherDestinationMemory(userDefaults: suiteA).loadLastDestinationPath(), "/tmp/fyluro-dest-a")
        XCTAssertNil(LauncherDestinationMemory(userDefaults: suiteB).loadLastDestinationPath())
    }

    func testScanProgressKeepsSourceScanStateScanningUntilScanCompleted() {
        let (suiteName, suiteDefaults) = makeIsolatedDefaults()
        defer { suiteDefaults.removePersistentDomain(forName: suiteName) }

        let viewModel = LauncherViewModel(
            sourceDefaulting: StubLauncherSourceDefaulting(path: nil),
            destinationDefaulting: StubLauncherDestinationDefaulting(path: nil),
            userDefaults: suiteDefaults,
            devHooksState: .disabled
        )

        let steps: [(filesChecked: Int, bytesChecked: Int64, photos: Int, photoBytes: Int64, videos: Int, videoBytes: Int64)] = [
            (1, 100, 1, 100, 0, 0),
            (10, 3_700, 7, 700, 3, 3_000),
            (29, 11_900, 19, 1_900, 10, 10_000),
        ]

        for step in steps {
            let candidates = step.photos + step.videos
            viewModel.apply(.scanProgress(
                filesChecked: step.filesChecked,
                bytesChecked: step.bytesChecked,
                candidates: candidates,
                photos: step.photos,
                photoBytes: step.photoBytes,
                videos: step.videos,
                videoBytes: step.videoBytes,
                audios: 0,
                audioBytes: 0,
                currentPath: "DCIM/100TEST/FILE.JPG"
            ))
            let expectedSummary = LauncherSourceScopeSummary(
                itemCount: candidates,
                photoCount: step.photos,
                videoCount: step.videos,
                audioCount: 0,
                totalBytes: step.photoBytes + step.videoBytes
            )
            XCTAssertEqual(viewModel.sourceScanState, .scanning(expectedSummary))
        }

        viewModel.apply(.scanCompleted(
            candidates: 29,
            photos: 19,
            photoBytes: 1_900,
            videos: 10,
            videoBytes: 10_000,
            audios: 0,
            audioBytes: 0
        ))
        let expectedFinalSummary = LauncherSourceScopeSummary(
            itemCount: 29,
            photoCount: 19,
            videoCount: 10,
            audioCount: 0,
            totalBytes: 11_900
        )
        XCTAssertEqual(viewModel.sourceScanState, .ready(expectedFinalSummary))
    }

    func testPreviewSourceScanPropagatesCancellationAndDoesNotFail() async throws {
        let (suiteName, suiteDefaults) = makeIsolatedDefaults()
        defer { suiteDefaults.removePersistentDomain(forName: suiteName) }

        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("fyluro-preview-cancel-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let scanner = CancellingStubLauncherSourceScanner()
        let viewModel = LauncherViewModel(
            sourceDefaulting: StubLauncherSourceDefaulting(path: nil),
            destinationDefaulting: StubLauncherDestinationDefaulting(path: nil),
            sourceScanner: scanner,
            userDefaults: suiteDefaults,
            devHooksState: .disabled
        )

        viewModel.sourcePath = tempRoot.path
        let entered = await scanner.waitForScanStart(timeout: 2.0)
        XCTAssertTrue(entered, "Expected preview scan to start")

        viewModel.sourceScanTask?.cancel()
        let sawCancelled = await scanner.waitForCancellationObserved(timeout: 2.0)
        XCTAssertTrue(sawCancelled, "Expected preview scan shouldCancel() to observe cancellation")

        let finished = await scanner.waitForScanExit(timeout: 2.0)
        XCTAssertTrue(finished, "Expected preview scan to exit after cancellation")
        await viewModel.sourceScanTask?.value

        if case .failed = viewModel.sourceScanState {
            XCTFail("Cancelled preview scan must not transition sourceScanState to .failed")
        }
    }

    #if FYLURO_DEV_HOOKS
    func testParseEnvironmentReturnsDisabledWhenEmptyOrWhitespace() {
        XCTAssertEqual(LauncherDevHooks.parse(environment: [:]), .disabled)
        XCTAssertEqual(
            LauncherDevHooks.parse(environment: [
                "FYLURO_DEV_SOURCE": "   \n ",
                "FYLURO_DEV_DESTINATION": "",
                "FYLURO_DEV_DEFAULTS_SUITE": "\t",
                "FYLURO_DEV_STATE_LOG": " ",
            ]),
            .disabled
        )
    }

    func testParseEnvironmentExtractsAllFourHookKeys() {
        let parsed = LauncherDevHooks.parse(environment: [
            "FYLURO_DEV_SOURCE": "  /tmp/src  ",
            "FYLURO_DEV_DESTINATION": " /tmp/dst\n",
            "FYLURO_DEV_DEFAULTS_SUITE": " com.example.suite ",
            "FYLURO_DEV_STATE_LOG": " /tmp/state.ndjson ",
        ])

        XCTAssertEqual(
            parsed,
            .enabled(
                LauncherDevHooks.Configuration(
                    sourcePath: "/tmp/src",
                    destinationPath: "/tmp/dst",
                    defaultsSuiteName: "com.example.suite",
                    stateLogPath: "/tmp/state.ndjson"
                )
            )
        )
    }

    func testPrepareDefaultsOnLaunchAppliesDevHookPathsBeforeSuggestedDefaults() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("fyluro-dev-hooks-\(UUID().uuidString)", isDirectory: true)
        let hookSource = tempRoot.appendingPathComponent("hook-source", isDirectory: true)
        let hookDest = tempRoot.appendingPathComponent("hook-dest", isDirectory: true)
        let stubSource = tempRoot.appendingPathComponent("stub-source", isDirectory: true)
        let stubDest = tempRoot.appendingPathComponent("stub-dest", isDirectory: true)
        for dir in [hookSource, hookDest, stubSource, stubDest] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let (suiteName, suiteDefaults) = makeIsolatedDefaults()
        defer { suiteDefaults.removePersistentDomain(forName: suiteName) }

        let viewModel = LauncherViewModel(
            sourceDefaulting: StubLauncherSourceDefaulting(path: stubSource.path),
            destinationDefaulting: StubLauncherDestinationDefaulting(path: stubDest.path),
            userDefaults: suiteDefaults,
            devHooksState: .enabled(
                LauncherDevHooks.Configuration(
                    sourcePath: hookSource.path,
                    destinationPath: hookDest.path,
                    defaultsSuiteName: suiteName,
                    stateLogPath: nil
                )
            )
        )

        viewModel.prepareDefaultsOnLaunch()

        XCTAssertEqual(viewModel.sourcePath, hookSource.path)
        XCTAssertEqual(viewModel.destinationPath, hookDest.path)
        XCTAssertEqual(viewModel.uiState, .ready)
    }

    func testStateLogAppendsValidNDJSONEvents() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("fyluro-dev-log-\(UUID().uuidString)", isDirectory: true)
        let logURL = tempRoot.appendingPathComponent("logs/state.ndjson")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let (suiteName, suiteDefaults) = makeIsolatedDefaults()
        defer { suiteDefaults.removePersistentDomain(forName: suiteName) }

        let viewModel = LauncherViewModel(
            sourceDefaulting: StubLauncherSourceDefaulting(path: nil),
            destinationDefaulting: StubLauncherDestinationDefaulting(path: nil),
            userDefaults: suiteDefaults,
            devHooksState: .enabled(
                LauncherDevHooks.Configuration(
                    sourcePath: nil,
                    destinationPath: nil,
                    defaultsSuiteName: suiteName,
                    stateLogPath: logURL.path
                )
            )
        )

        viewModel.prepareDefaultsOnLaunch()
        viewModel.applyFilmMode(
            FilmModeOverride(
                year: 2026,
                month: 12,
                camera: "Leica M6",
                filmStock: "Portra 400",
                iso: 400,
                creator: nil,
                copyright: nil
            )
        )

        let contents = try String(contentsOf: logURL, encoding: .utf8)
        let lines = contents.split(separator: "\n").map(String.init)
        XCTAssertEqual(lines.count, 2)

        let events = try lines.map { line -> [String: Any] in
            let data = Data(line.utf8)
            let object = try JSONSerialization.jsonObject(with: data)
            return try XCTUnwrap(object as? [String: Any])
        }

        XCTAssertEqual(events[0]["event"] as? String, "launch_prepared")
        XCTAssertEqual(events[0]["ui_state"] as? String, "idle")
        XCTAssertNotNil(events[0]["timestamp"] as? String)

        XCTAssertEqual(events[1]["event"] as? String, "film_mode")
        XCTAssertEqual(events[1]["state"] as? String, "enabled")
        XCTAssertNotNil(events[1]["timestamp"] as? String)
    }

    func testStateLogEmitsSingleSourceScanReadyEventAfterScanProgressUpdates() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("fyluro-dev-scan-log-\(UUID().uuidString)", isDirectory: true)
        let logURL = tempRoot.appendingPathComponent("logs/state.ndjson")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let (suiteName, suiteDefaults) = makeIsolatedDefaults()
        defer { suiteDefaults.removePersistentDomain(forName: suiteName) }

        let viewModel = LauncherViewModel(
            sourceDefaulting: StubLauncherSourceDefaulting(path: nil),
            destinationDefaulting: StubLauncherDestinationDefaulting(path: nil),
            userDefaults: suiteDefaults,
            devHooksState: .enabled(
                LauncherDevHooks.Configuration(
                    sourcePath: nil,
                    destinationPath: nil,
                    defaultsSuiteName: suiteName,
                    stateLogPath: logURL.path
                )
            )
        )

        let steps: [(photos: Int, videos: Int)] = [
            (1, 0),
            (7, 3),
            (15, 5),
            (19, 10),
        ]

        for step in steps {
            let candidates = step.photos + step.videos
            let photoBytes = Int64(step.photos * 100)
            let videoBytes = Int64(step.videos * 1_000)
            viewModel.apply(.scanProgress(
                filesChecked: candidates,
                bytesChecked: photoBytes + videoBytes,
                candidates: candidates,
                photos: step.photos,
                photoBytes: photoBytes,
                videos: step.videos,
                videoBytes: videoBytes,
                audios: 0,
                audioBytes: 0,
                currentPath: "DCIM/100TEST/FILE.JPG"
            ))
        }

        XCTAssertFalse(FileManager.default.fileExists(atPath: logURL.path))

        viewModel.apply(.scanCompleted(
            candidates: 29,
            photos: 19,
            photoBytes: 1_900,
            videos: 10,
            videoBytes: 10_000,
            audios: 0,
            audioBytes: 0
        ))

        let contents = try String(contentsOf: logURL, encoding: .utf8)
        let lines = contents.split(separator: "\n").map(String.init)
        XCTAssertEqual(lines.count, 1)

        let data = Data(lines[0].utf8)
        let event = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(event["event"] as? String, "source_scan")
        XCTAssertEqual(event["state"] as? String, "ready")
        XCTAssertEqual(event["photo_count"] as? String, "19")
        XCTAssertEqual(event["video_count"] as? String, "10")
        XCTAssertEqual(event["audio_count"] as? String, "0")
    }

    func testParseEnvironmentExtractsScreenshotConfigurationWithDefaults() {
        let parsed = LauncherDevHooks.parse(environment: [
            "FYLURO_DEV_SCREENSHOTS_DIR": "  /tmp/fyluro-shots  ",
        ])

        XCTAssertEqual(
            parsed,
            .enabled(
                LauncherDevHooks.Configuration(
                    sourcePath: nil,
                    destinationPath: nil,
                    defaultsSuiteName: nil,
                    stateLogPath: nil,
                    screenshots: LauncherDevHooks.ScreenshotConfiguration(
                        outputDirectory: "/tmp/fyluro-shots",
                        preset: .all,
                        appearance: .dark,
                        filterNames: []
                    )
                )
            )
        )
    }

    func testParseEnvironmentParsesScreenshotOptionsAndFilters() {
        let parsed = LauncherDevHooks.parse(environment: [
            "FYLURO_DEV_SCREENSHOTS_DIR": "/tmp/fyluro-shots",
            "FYLURO_DEV_SCREENSHOTS_PRESET": " SITE ",
            "FYLURO_DEV_SCREENSHOTS_APPEARANCE": "Both",
            "FYLURO_DEV_SCREENSHOTS_SHOTS": " setup-ready , Settings-Paths , , ",
        ])

        XCTAssertEqual(
            parsed,
            .enabled(
                LauncherDevHooks.Configuration(
                    sourcePath: nil,
                    destinationPath: nil,
                    defaultsSuiteName: nil,
                    stateLogPath: nil,
                    screenshots: LauncherDevHooks.ScreenshotConfiguration(
                        outputDirectory: "/tmp/fyluro-shots",
                        preset: .site,
                        appearance: .both,
                        filterNames: ["setup-ready", "settings-paths"]
                    )
                )
            )
        )
    }

    func testParseEnvironmentReturnsDisabledWhenScreenshotDirIsWhitespace() {
        let parsed = LauncherDevHooks.parse(environment: [
            "FYLURO_DEV_SCREENSHOTS_DIR": "   \t ",
            "FYLURO_DEV_SCREENSHOTS_PRESET": "site",
            "FYLURO_DEV_SCREENSHOTS_APPEARANCE": "light",
            "FYLURO_DEV_SCREENSHOTS_SHOTS": "setup-ready",
        ])

        XCTAssertEqual(parsed, .disabled)
    }

    func testCameraCatalogFileLocationIsolatesUnderDevHooksDefaultsSuite() {
        let suiteName = "com.thanosam.fyluro.shots.\(UUID().uuidString)"
        let devHooksState = LauncherDevHooks.State.enabled(
            LauncherDevHooks.Configuration(
                sourcePath: nil,
                destinationPath: nil,
                defaultsSuiteName: suiteName,
                stateLogPath: nil
            )
        )

        let isolatedURL = LauncherCameraCatalogFileLocation.fileURL(
            environment: [:],
            devHooksState: devHooksState
        )
        XCTAssertEqual(isolatedURL.lastPathComponent, "fyluro-dev-camera-catalog-\(suiteName).json")
        XCTAssertTrue(isolatedURL.path.hasPrefix(FileManager.default.temporaryDirectory.path))

        let defaultURL = LauncherCameraCatalogFileLocation.fileURL(
            environment: [:],
            devHooksState: .disabled
        )
        XCTAssertEqual(defaultURL, CameraUserCatalogFileLocation.fileURL(environment: [:]))
    }
    #else
    func testDevHooksRemainDisabledWithoutCompileFlag() {
        let state = LauncherDevHooks.current(environment: [
            "FYLURO_DEV_SOURCE": "/tmp/src",
            "FYLURO_DEV_DESTINATION": "/tmp/dst",
            "FYLURO_DEV_DEFAULTS_SUITE": "com.example.suite",
            "FYLURO_DEV_STATE_LOG": "/tmp/state.ndjson",
        ])

        XCTAssertEqual(state, .disabled)
        XCTAssertTrue(LauncherDevHooks.resolveUserDefaults(for: state) === UserDefaults.standard)
    }
    #endif
}

private final class CancellingStubLauncherSourceScanner: LauncherSourceScanning, @unchecked Sendable {
    private let lock = NSLock()
    private var started = false
    private var observedCancellation = false
    private var exited = false

    private func waitUntil(timeout: TimeInterval, _ predicate: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            lock.lock()
            let done = predicate()
            lock.unlock()
            if done {
                return true
            }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        lock.lock()
        defer { lock.unlock() }
        return predicate()
    }

    func waitForScanStart(timeout: TimeInterval) async -> Bool {
        await waitUntil(timeout: timeout) { started }
    }

    func waitForCancellationObserved(timeout: TimeInterval) async -> Bool {
        await waitUntil(timeout: timeout) { observedCancellation }
    }

    func waitForScanExit(timeout: TimeInterval) async -> Bool {
        await waitUntil(timeout: timeout) { exited }
    }

    func scan(
        sourcePath: String,
        mode: SourceScanMode,
        metadataCache: (any SourceScanMetadataCaching)?,
        shouldCancel: () -> Bool,
        progress: (@Sendable (ScanProgressSnapshot) -> Void)?
    ) throws -> IngestPreparation {
        lock.lock()
        started = true
        lock.unlock()
        defer {
            lock.lock()
            exited = true
            lock.unlock()
        }

        let deadline = Date().addingTimeInterval(2.0)
        while Date() < deadline {
            if shouldCancel() {
                lock.lock()
                observedCancellation = true
                lock.unlock()
                throw SourceScannerError.cancelled
            }
            Thread.sleep(forTimeInterval: 0.005)
        }

        return IngestPreparation(
            scanSummary: ScanSummary(
                candidates: [],
                photoCount: 0,
                videoCount: 0,
                photoBytes: 0,
                videoBytes: 0,
                filesInTypicalLocations: 0,
                filesOutsideTypicalLocations: 0,
                errors: []
            ),
            cameraInferenceByPath: [:],
            plan: nil
        )
    }
}
