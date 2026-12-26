import Foundation
import FyluroCore
import FyluroEngine
import XCTest
@testable import fyluroLauncher

private final class CountingArchivePathSchemeInspector: ArchivePathSchemeInspecting, @unchecked Sendable {
    private let lock = NSLock()
    private var inspectCallCount = 0
    var nextFingerprint: DestinationReceiptsFingerprint
    var nextInspection: ArchivePathSchemeInspection

    init(
        fingerprint: DestinationReceiptsFingerprint,
        inspection: ArchivePathSchemeInspection
    ) {
        self.nextFingerprint = fingerprint
        self.nextInspection = inspection
    }

    var inspectCalls: Int {
        lock.lock(); defer { lock.unlock() }
        return inspectCallCount
    }

    func fingerprint(destinationURL: URL) -> DestinationReceiptsFingerprint {
        lock.lock(); defer { lock.unlock() }
        return nextFingerprint
    }

    func inspect(destinationURL: URL) -> ArchivePathSchemeInspection {
        lock.lock(); defer { lock.unlock() }
        inspectCallCount += 1
        return nextInspection
    }
}

final class LauncherDestinationPathSchemeTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("fyluro-dest-scheme-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
        try super.tearDownWithError()
    }

    func testPlistCacheHitsOnMatchingFingerprintInvalidatesOnChangeAndRecoversWhenCorrupt() throws {
        let destURL = tempRoot.appendingPathComponent("dest", isDirectory: true)
        try FileManager.default.createDirectory(at: destURL, withIntermediateDirectories: true)
        let cacheURL = tempRoot.appendingPathComponent("cache.plist", isDirectory: false)
        let cache = LauncherDestinationPathSchemePlistCache(fileURL: cacheURL)

        let schemeA = ImportPathScheme.default
        let schemeB = ImportPathScheme(
            chronologicalLayout: .yearMonthNested,
            includeCameraFolder: false,
            splitPhotoCompression: false
        )
        let fp1 = DestinationReceiptsFingerprint(
            receiptsDirectoryExists: true,
            directoryModificationTimeInterval: 100,
            ndjsonFileCount: 1,
            newestFileName: "s1.ndjson"
        )
        let recordedAt = Date(timeIntervalSince1970: 1_766_736_000)
        let inspector = CountingArchivePathSchemeInspector(
            fingerprint: fp1,
            inspection: ArchivePathSchemeInspection(
                resolution: .detected(
                    schemeString: schemeA.receiptPathSchemeString,
                    parsedScheme: schemeA,
                    sessionID: "s1",
                    recordedAt: recordedAt,
                    historyContainsMultipleSchemes: false
                ),
                fingerprint: fp1
            )
        )

        // First call misses and populates cache.
        let first = cache.resolve(destinationURL: destURL, inspector: inspector)
        XCTAssertEqual(inspector.inspectCalls, 1)
        if case .detected(let scheme, _, _, _, _) = first {
            XCTAssertEqual(scheme, schemeA.receiptPathSchemeString)
        } else {
            XCTFail("Expected .detected")
        }

        // Second call with unchanged fingerprint hits cache without inspect().
        let second = cache.resolve(destinationURL: destURL, inspector: inspector)
        XCTAssertEqual(inspector.inspectCalls, 1)
        XCTAssertEqual(second, first)

        // Stable key generation.
        let key1 = LauncherDestinationCacheKey.makeKey(for: destURL)
        let key2 = LauncherDestinationCacheKey.makeKey(for: destURL)
        XCTAssertFalse(key1.isEmpty)
        XCTAssertEqual(key1, key2)

        // Fingerprint change invalidates cache and calls inspect().
        let fp2 = DestinationReceiptsFingerprint(
            receiptsDirectoryExists: true,
            directoryModificationTimeInterval: 200,
            ndjsonFileCount: 2,
            newestFileName: "s2.ndjson"
        )
        inspector.nextFingerprint = fp2
        inspector.nextInspection = ArchivePathSchemeInspection(
            resolution: .detected(
                schemeString: schemeB.receiptPathSchemeString,
                parsedScheme: schemeB,
                sessionID: "s2",
                recordedAt: recordedAt.addingTimeInterval(10),
                historyContainsMultipleSchemes: true
            ),
            fingerprint: fp2
        )
        let third = cache.resolve(destinationURL: destURL, inspector: inspector)
        XCTAssertEqual(inspector.inspectCalls, 2)
        if case .detected(let scheme, _, _, _, let multiple) = third {
            XCTAssertEqual(scheme, schemeB.receiptPathSchemeString)
            XCTAssertTrue(multiple)
        } else {
            XCTFail("Expected .detected with schemeB")
        }

        // Corrupt plist recovers gracefully by rebuilding from inspector.
        try Data("not-a-valid-plist".utf8).write(to: cacheURL)
        let fourth = cache.resolve(destinationURL: destURL, inspector: inspector)
        XCTAssertEqual(inspector.inspectCalls, 3)
        XCTAssertEqual(fourth, third)

        // recordQualifyingRun updates cache directly so next resolve avoids inspect().
        let fp3 = DestinationReceiptsFingerprint(
            receiptsDirectoryExists: true,
            directoryModificationTimeInterval: 300,
            ndjsonFileCount: 3,
            newestFileName: "s3.ndjson"
        )
        inspector.nextFingerprint = fp3
        cache.recordQualifyingRun(
            destinationURL: destURL,
            schemeString: schemeA.receiptPathSchemeString,
            sessionID: "s3",
            recordedAt: recordedAt.addingTimeInterval(20),
            historyContainsMultipleSchemes: false,
            inspector: inspector
        )
        let fifth = cache.resolve(destinationURL: destURL, inspector: inspector)
        XCTAssertEqual(inspector.inspectCalls, 3)
        if case .detected(let scheme, _, let sessionID, _, let multiple) = fifth {
            XCTAssertEqual(scheme, schemeA.receiptPathSchemeString)
            XCTAssertEqual(sessionID, "s3")
            XCTAssertTrue(multiple)
        } else {
            XCTFail("Expected .detected from recordQualifyingRun")
        }
    }

    @MainActor
    func testViewModelGatingPerRunChoiceSettingsReactivityAndUnreadableReceipts() async throws {
        let sourceURL = tempRoot.appendingPathComponent("source", isDirectory: true)
        let destURL = tempRoot.appendingPathComponent("dest", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destURL, withIntermediateDirectories: true)

        let schemeA = ImportPathScheme.default
        let schemeBConfig = LauncherPathSchemeConfiguration(
            chronologicalLayout: .yearMonthNested,
            includeCameraFolder: false,
            splitPhotoCompression: false
        )
        let schemeB = schemeBConfig.corePathScheme
        let fp = DestinationReceiptsFingerprint(
            receiptsDirectoryExists: true,
            directoryModificationTimeInterval: 100,
            ndjsonFileCount: 1,
            newestFileName: "s1.ndjson"
        )
        let inspector = CountingArchivePathSchemeInspector(
            fingerprint: fp,
            inspection: ArchivePathSchemeInspection(
                resolution: .detected(
                    schemeString: schemeA.receiptPathSchemeString,
                    parsedScheme: schemeA,
                    sessionID: "s1",
                    recordedAt: Date(timeIntervalSince1970: 1_766_736_000),
                    historyContainsMultipleSchemes: false
                ),
                fingerprint: fp
            )
        )
        let cacheURL = tempRoot.appendingPathComponent("vm-cache.plist", isDirectory: false)
        let pathSchemeStore = LauncherPathSchemeSettingsStore(
            pathSchemeRemembering: StubLauncherPathSchemeRemembering(initialConfiguration: schemeBConfig)
        )

        let suiteName = "LauncherDestinationPathSchemeTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let viewModel = LauncherViewModel(
            sourceDefaulting: StubLauncherSourceDefaulting(path: nil),
            destinationRemembering: StubLauncherDestinationRemembering(initialPath: nil),
            destinationDefaulting: StubLauncherDestinationDefaulting(path: nil),
            pathSchemeSettingsStore: pathSchemeStore,
            pathSchemeInspector: inspector,
            destinationPathSchemeCache: LauncherDestinationPathSchemePlistCache(fileURL: cacheURL),
            filmModeRemembering: LauncherFilmModeMemory(userDefaults: defaults),
            cameraLabelsPreference: StubCameraLabelsPreference(isEnabled: false),
            bookmarkStore: LauncherSecurityScopedBookmarkStore(userDefaults: defaults),
            userDefaults: defaults,
            workspaceNotificationCenter: NotificationCenter()
        )
        viewModel.hasPreparedLaunchDefaults = true
        viewModel.sourcePath = sourceURL.path
        viewModel.destinationPath = destURL.path
        viewModel.sourceScanTask?.cancel()
        viewModel.sourceScanTask = nil
        viewModel.sourceScanState = .ready(LauncherHIGTestHarness.makeSampleSummary(
            photoCount: 1,
            videoCount: 0,
            audioCount: 0,
            sidecarCount: 0,
            totalBytes: 100,
            cameraCount: 1
        ))
        viewModel.runState = .ready

        try await waitUntilMain {
            if case .mismatch = viewModel.destinationPathSchemeState {
                return true
            }
            return false
        }
        XCTAssertFalse(viewModel.isImportReady)
        XCTAssertNotNil(viewModel.destinationPathSchemeBanner)

        // Safe primary action uses archive scheme for this run only; Settings stay unchanged.
        viewModel.acceptArchivePathSchemeForCurrentRun()
        XCTAssertTrue(viewModel.isImportReady)
        let archiveRequest = viewModel.ingestRequest()
        XCTAssertEqual(archiveRequest.pathScheme, schemeA)
        XCTAssertFalse(archiveRequest.allowPathSchemeChange)
        XCTAssertEqual(pathSchemeStore.appliedConfiguration, schemeBConfig)

        // Reset re-blocks Import.
        viewModel.resetPathSchemeResolution()
        XCTAssertFalse(viewModel.isImportReady)

        // Secondary action keeps Settings scheme and sets per-run override.
        viewModel.acceptSettingsPathSchemeOverrideForCurrentRun()
        XCTAssertTrue(viewModel.isImportReady)
        let overrideRequest = viewModel.ingestRequest()
        XCTAssertEqual(overrideRequest.pathScheme, schemeB)
        XCTAssertTrue(overrideRequest.allowPathSchemeChange)

        // Updating Settings to match archive automatically resolves mismatch to .compatible.
        pathSchemeStore.draftConfiguration = .default
        pathSchemeStore.applyDraft()
        try await waitUntilMain {
            viewModel.destinationPathSchemeState == .compatible
        }
        XCTAssertTrue(viewModel.isImportReady)
        XCTAssertNil(viewModel.destinationPathSchemeBanner)

        // Unreadable receipts block Import until user accepts override.
        let fpBad = DestinationReceiptsFingerprint(
            receiptsDirectoryExists: true,
            directoryModificationTimeInterval: 200,
            ndjsonFileCount: 2,
            newestFileName: "bad.ndjson"
        )
        inspector.nextFingerprint = fpBad
        inspector.nextInspection = ArchivePathSchemeInspection(
            resolution: .unreadableReceipts(unreadableFiles: ["bad.ndjson"]),
            fingerprint: fpBad
        )
        pathSchemeStore.draftConfiguration = schemeBConfig
        pathSchemeStore.applyDraft()
        try await waitUntilMain {
            if case .unreadableReceipts = viewModel.destinationPathSchemeState {
                return true
            }
            return false
        }
        XCTAssertFalse(viewModel.isImportReady)
        viewModel.acceptUnreadableReceiptsOverrideForCurrentRun()
        XCTAssertTrue(viewModel.isImportReady)
        XCTAssertTrue(viewModel.ingestRequest().allowPathSchemeChange)
    }

    @MainActor
    func testEndToEndSchemeMismatchMatchAndOverrideWithRealEngine() async throws {
        let sourceURL = tempRoot.appendingPathComponent("card", isDirectory: true)
        let destURL = tempRoot.appendingPathComponent("archive", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceURL.appendingPathComponent("DCIM"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destURL, withIntermediateDirectories: true)
        try Data("fake-jpeg-bytes".utf8).write(to: sourceURL.appendingPathComponent("DCIM/IMG_0001.JPG"))

        let schemeA = ImportPathScheme.default
        let schemeBConfig = LauncherPathSchemeConfiguration(
            chronologicalLayout: .yearMonthNested,
            includeCameraFolder: false,
            splitPhotoCompression: false
        )
        let schemeB = schemeBConfig.corePathScheme
        let cacheURL = tempRoot.appendingPathComponent("e2e-cache.plist", isDirectory: false)
        let pathSchemeStore = LauncherPathSchemeSettingsStore(
            pathSchemeRemembering: StubLauncherPathSchemeRemembering(initialConfiguration: .default)
        )
        let suiteName = "LauncherDestinationPathSchemeE2E.\(UUID().uuidString)"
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
            ingestRunnerFactory: { request, cache in
                IngestSession.begin(request: request, previewMetadataCache: cache)
            }
        )
        viewModel.hasPreparedLaunchDefaults = true
        viewModel.sourcePath = sourceURL.path
        viewModel.destinationPath = destURL.path

        try await waitUntilMain(timeout: 15) {
            viewModel.isImportReady && viewModel.destinationPathSchemeState == .compatible
        }

        // Run 1 under default scheme A.
        viewModel.startIngest()
        try await waitUntilMain(timeout: 30) {
            (viewModel.uiState == .success || viewModel.uiState == .failure) && !viewModel.isRunning
        }
        XCTAssertEqual(viewModel.uiState, .success)

        // Change Settings to scheme B -> mismatch detected on return to setup.
        pathSchemeStore.draftConfiguration = schemeBConfig
        pathSchemeStore.applyDraft()
        viewModel.returnToSetup()
        try await waitUntilMain(timeout: 15) {
            if case .mismatch = viewModel.destinationPathSchemeState {
                return true
            }
            return false
        }
        XCTAssertFalse(viewModel.isImportReady)

        // Run 2 chooses archive scheme A -> idempotent rerun, Settings stay scheme B.
        viewModel.acceptArchivePathSchemeForCurrentRun()
        try await waitUntilMain(timeout: 15) { viewModel.isImportReady }
        viewModel.startIngest()
        try await waitUntilMain(timeout: 30) {
            (viewModel.uiState == .success || viewModel.uiState == .failure) && !viewModel.isRunning
        }
        XCTAssertEqual(viewModel.uiState, .success)
        XCTAssertTrue(viewModel.isIdempotentRerun)
        XCTAssertEqual(pathSchemeStore.appliedConfiguration, schemeBConfig)

        // Run 3 overrides with Settings scheme B -> receipt logs override fields.
        viewModel.returnToSetup()
        try await waitUntilMain(timeout: 15) {
            if case .mismatch = viewModel.destinationPathSchemeState {
                return true
            }
            return false
        }
        viewModel.acceptSettingsPathSchemeOverrideForCurrentRun()
        try await waitUntilMain(timeout: 15) { viewModel.isImportReady }
        viewModel.startIngest()
        try await waitUntilMain(timeout: 30) {
            (viewModel.uiState == .success || viewModel.uiState == .failure) && !viewModel.isRunning
        }
        XCTAssertEqual(viewModel.uiState, .success)

        let receiptData = try Data(contentsOf: URL(fileURLWithPath: viewModel.receiptPath))
        let receiptLines = String(decoding: receiptData, as: UTF8.self).split(separator: "\n")
        let events = try receiptLines.compactMap {
            try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
        }
        let summaryData = try XCTUnwrap(events.first(where: { $0["event_type"] as? String == "SUMMARY" })?["data"] as? [String: Any])
        XCTAssertEqual(summaryData["path_scheme_override"] as? Bool, true)
        XCTAssertEqual(summaryData["previous_path_scheme"] as? String, schemeA.receiptPathSchemeString)
        XCTAssertEqual(summaryData["path_scheme"] as? String, schemeB.receiptPathSchemeString)

        // After override run, archive scheme matches Settings scheme B.
        viewModel.returnToSetup()
        try await waitUntilMain(timeout: 15) {
            viewModel.destinationPathSchemeState == .compatible
        }
    }

    @MainActor
    func testCustomTemplateReceiptCrossMacRecoveryAndStructuralMatching() async throws {
        let destURL = tempRoot.appendingPathComponent("dest-custom", isDirectory: true)
        try FileManager.default.createDirectory(at: destURL, withIntermediateDirectories: true)

        let customTemplate = try FolderTemplate(canonicalString: "{YYYY}/{YYYY}-{MM}-{DD}/{camera_model}/{media_type}")
        let customScheme = ImportPathScheme(template: customTemplate)
        let customReceiptString = customScheme.receiptPathSchemeString
        let cacheURL = tempRoot.appendingPathComponent("custom-cache.plist", isDirectory: false)
        let pathSchemeStore = LauncherPathSchemeSettingsStore(
            pathSchemeRemembering: StubLauncherPathSchemeRemembering(initialConfiguration: .default)
        )
        let suiteName = "LauncherCustomPathScheme.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let fingerprint = DestinationReceiptsFingerprint(
            receiptsDirectoryExists: true,
            directoryModificationTimeInterval: 100,
            ndjsonFileCount: 1,
            newestFileName: "session-custom.ndjson"
        )
        let inspector = CountingArchivePathSchemeInspector(
            fingerprint: fingerprint,
            inspection: ArchivePathSchemeInspection(
                resolution: .detected(
                    schemeString: customReceiptString,
                    parsedScheme: customScheme,
                    sessionID: "session-custom",
                    recordedAt: Date(),
                    historyContainsMultipleSchemes: false
                ),
                fingerprint: fingerprint
            )
        )

        let viewModel = LauncherViewModel(
            sourceDefaulting: StubLauncherSourceDefaulting(path: nil),
            destinationRemembering: StubLauncherDestinationRemembering(initialPath: nil),
            destinationDefaulting: StubLauncherDestinationDefaulting(path: nil),
            pathSchemeSettingsStore: pathSchemeStore,
            pathSchemeInspector: inspector,
            destinationPathSchemeCache: LauncherDestinationPathSchemePlistCache(fileURL: cacheURL),
            filmModeRemembering: LauncherFilmModeMemory(userDefaults: defaults),
            cameraLabelsPreference: StubCameraLabelsPreference(isEnabled: false),
            bookmarkStore: LauncherSecurityScopedBookmarkStore(userDefaults: defaults),
            userDefaults: defaults,
            workspaceNotificationCenter: NotificationCenter()
        )
        viewModel.hasPreparedLaunchDefaults = true
        viewModel.destinationPath = destURL.path

        try await waitUntilMain {
            if case .mismatch = viewModel.destinationPathSchemeState {
                return true
            }
            return false
        }

        // Cross-Mac recovery applies the custom archive scheme for this run only; Settings remain default.
        viewModel.acceptArchivePathSchemeForCurrentRun()
        XCTAssertEqual(viewModel.destinationPathSchemeState.effectiveRunPathSchemeOverride, customScheme)
        XCTAssertEqual(pathSchemeStore.appliedConfiguration, .default)

        // When Settings match the custom template structurally, state becomes compatible.
        pathSchemeStore.loadDraft(template: customTemplate)
        pathSchemeStore.applyDraft()
        viewModel.scheduleDestinationPathSchemeCheckIfNeeded()
        try await waitUntilMain {
            if case .compatible = viewModel.destinationPathSchemeState {
                return true
            }
            return false
        }
    }

    @MainActor
    private func waitUntilMain(timeout: TimeInterval = 5.0, _ predicate: @escaping () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !predicate() && Date() < deadline {
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTAssertTrue(predicate(), "Timed out waiting for condition after \(timeout)s")
    }
}
