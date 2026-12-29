#if FYLURO_DEV_HOOKS
import AppKit
import Foundation
import FyluroCore
import FyluroEngine
import SwiftUI

/// Drives live macOS windows through deterministic UI states and executes the
/// `req-<n>.json` -> `screencapture -l <windowID>` -> `done` handshake for
/// `scripts/capture-screenshots.sh`. Compiled only under `-DFYLURO_DEV_HOOKS`.
@MainActor
final class LauncherScreenshotDriver: ObservableObject {
    private enum DriverPhase {
        case idle
        case running
        case finished
    }

    fileprivate enum WindowTarget {
        case main
        case mainWithFilmModeSheet
        case settings(LauncherSettingsTab)
    }

    enum ScreenshotShot: String, CaseIterable, Sendable {
        case setupEmptySource = "01-setup-empty-source"
        case setupReady = "02-setup-ready"
        case setupPlannedTree = "03-setup-planned-tree"
        case setupFilmMode = "04-setup-film-mode"
        case setupFilmModeDayNotice = "05-setup-film-mode-day-notice"
        case setupLowSpaceBlocked = "06-setup-low-space-blocked"
        case setupSchemeMismatch = "07-setup-scheme-mismatch"
        case setupEmptyMedia = "08-setup-empty-media"
        case setupUnreadableSource = "09-setup-unreadable-source"
        case setupRouteError = "10-setup-route-error"
        case importingCopyActivity = "11-importing-copy-activity"
        case completeFresh = "12-complete-fresh"
        case completeIdempotent = "13-complete-idempotent"
        case completeWarnings = "14-complete-warnings"
        case stopped = "15-stopped"
        case failed = "16-failed"
        case sheetFilmMode = "17-sheet-film-mode"
        case settingsPaths = "18-settings-paths"
        case settingsPathsCustom = "19-settings-paths-custom"
        case settingsCameraLabelsDisabled = "20-settings-camera-labels-disabled"
        case settingsCameraLabelsEnabled = "21-settings-camera-labels-enabled"

        var siteFileName: String? {
            switch self {
            case .setupReady:
                return "setup-ready"
            case .setupPlannedTree:
                return "setup-planned-tree"
            case .setupFilmMode:
                return "setup-film-mode"
            case .importingCopyActivity:
                return "importing-activity"
            case .completeFresh:
                return "complete-fresh"
            case .sheetFilmMode:
                return "sheet-film-mode"
            case .settingsPaths:
                return "settings-paths"
            case .settingsCameraLabelsEnabled:
                return "settings-camera-labels"
            case .setupEmptySource,
                 .setupFilmModeDayNotice,
                 .setupLowSpaceBlocked,
                 .setupSchemeMismatch,
                 .setupEmptyMedia,
                 .setupUnreadableSource,
                 .setupRouteError,
                 .completeIdempotent,
                 .completeWarnings,
                 .stopped,
                 .failed,
                 .settingsPathsCustom,
                 .settingsCameraLabelsDisabled:
                return nil
            }
        }

        fileprivate var windowTarget: WindowTarget {
            switch self {
            case .sheetFilmMode:
                return .mainWithFilmModeSheet
            case .settingsPaths, .settingsPathsCustom:
                return .settings(.paths)
            case .settingsCameraLabelsDisabled, .settingsCameraLabelsEnabled:
                return .settings(.cameraLabels)
            case .setupEmptySource,
                 .setupReady,
                 .setupPlannedTree,
                 .setupFilmMode,
                 .setupFilmModeDayNotice,
                 .setupLowSpaceBlocked,
                 .setupSchemeMismatch,
                 .setupEmptyMedia,
                 .setupUnreadableSource,
                 .setupRouteError,
                 .importingCopyActivity,
                 .completeFresh,
                 .completeIdempotent,
                 .completeWarnings,
                 .stopped,
                 .failed:
                return .main
            }
        }

        func fileStem(for preset: LauncherDevHooks.ScreenshotPreset) -> String {
            switch preset {
            case .all:
                return rawValue
            case .site:
                return siteFileName ?? rawValue
            }
        }
    }

    private struct Fixtures {
        let rootURL: URL
        let sourceURL: URL
        let destinationURL: URL
        let stagingURL: URL
        let receiptURL: URL
        let finalMediaURL: URL

        static func create() throws -> Fixtures {
            let rootURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("fyluro-screenshot-fixtures-\(UUID().uuidString)", isDirectory: true)
            let sourceURL = rootURL.appendingPathComponent("SONY_SD", isDirectory: true)
            let destinationURL = rootURL.appendingPathComponent("Archive", isDirectory: true)
            let stagingURL = destinationURL
                .appendingPathComponent("_ingest_staging", isDirectory: true)
                .appendingPathComponent("run-001", isDirectory: true)
            let receiptsDir = destinationURL.appendingPathComponent("_ingest_receipts", isDirectory: true)
            let receiptURL = receiptsDir.appendingPathComponent("receipt.jsonl")
            let finalMediaURL = destinationURL
                .appendingPathComponent("2026", isDirectory: true)
                .appendingPathComponent("202610", isDirectory: true)
                .appendingPathComponent("sony-a7iv", isDirectory: true)
                .appendingPathComponent("Photos", isDirectory: true)

            let fileManager = FileManager.default
            try fileManager.createDirectory(at: sourceURL, withIntermediateDirectories: true)
            try fileManager.createDirectory(at: stagingURL, withIntermediateDirectories: true)
            try fileManager.createDirectory(at: receiptsDir, withIntermediateDirectories: true)
            try fileManager.createDirectory(at: finalMediaURL, withIntermediateDirectories: true)
            fileManager.createFile(atPath: receiptURL.path, contents: Data("{\"event\":\"session\"}\n".utf8))

            return Fixtures(
                rootURL: rootURL,
                sourceURL: sourceURL,
                destinationURL: destinationURL,
                stagingURL: stagingURL,
                receiptURL: receiptURL,
                finalMediaURL: finalMediaURL
            )
        }

        func cleanup() {
            try? FileManager.default.removeItem(at: rootURL)
        }
    }

    private struct ManifestEntry: Encodable {
        let shot: String
        let image: String
        let appearance: String
        let windowWidth: CGFloat
        let windowHeight: CGFloat
        let backingScaleFactor: CGFloat
    }

    private struct Manifest: Encodable {
        let preset: String
        let appearance: String
        let shots: [ManifestEntry]
    }

    private let configuration: LauncherDevHooks.ScreenshotConfiguration?
    private let pathSchemeSettingsStore: LauncherPathSchemeSettingsStore
    private let pathTemplatesStore: LauncherPathTemplatesStore
    private let cameraCatalogStore: LauncherCameraCatalogStore
    private let settingsNavigationState: LauncherSettingsNavigationState

    private var phase: DriverPhase = .idle
    private weak var mainWindow: NSWindow?
    private weak var settingsWindow: NSWindow?
    private weak var mainViewModel: LauncherViewModel?
    private var setFilmModeSheetPresented: ((Bool) -> Void)?
    private var requestIndex = 0

    private static let displaySourcePath = "/Volumes/SONY_SD"
    private static let displayDestinationPath = "/Users/alex/Pictures/Archive"

    init(
        configuration: LauncherDevHooks.ScreenshotConfiguration?,
        pathSchemeSettingsStore: LauncherPathSchemeSettingsStore,
        pathTemplatesStore: LauncherPathTemplatesStore,
        cameraCatalogStore: LauncherCameraCatalogStore,
        settingsNavigationState: LauncherSettingsNavigationState
    ) {
        self.configuration = configuration
        self.pathSchemeSettingsStore = pathSchemeSettingsStore
        self.pathTemplatesStore = pathTemplatesStore
        self.cameraCatalogStore = cameraCatalogStore
        self.settingsNavigationState = settingsNavigationState
    }

    var hasConfiguration: Bool {
        configuration != nil
    }

    func registerMainWindow(_ window: NSWindow) {
        mainWindow = window
        startIfReady()
    }

    func registerSettingsWindow(_ window: NSWindow) {
        settingsWindow = window
    }

    func registerMainViewModel(
        _ viewModel: LauncherViewModel,
        setFilmModeSheetPresented: @escaping (Bool) -> Void
    ) {
        mainViewModel = viewModel
        self.setFilmModeSheetPresented = setFilmModeSheetPresented
        startIfReady()
    }

    func startIfReady() {
        guard phase == .idle,
              let configuration,
              mainWindow != nil,
              mainViewModel != nil,
              setFilmModeSheetPresented != nil else {
            return
        }

        phase = .running
        Task { @MainActor [weak self] in
            await self?.run(configuration: configuration)
        }
    }

    private func run(configuration: LauncherDevHooks.ScreenshotConfiguration) async {
        let outputURL = URL(fileURLWithPath: configuration.outputDirectory, isDirectory: true)
        var fixtures: Fixtures?
        var manifestEntries: [ManifestEntry] = []

        do {
            try FileManager.default.createDirectory(at: outputURL, withIntermediateDirectories: true)
            let createdFixtures = try Fixtures.create()
            fixtures = createdFixtures

            let shots = selectedShots(for: configuration)
            let passes = appearancePasses(for: configuration.appearance)

            NSApp.activate(ignoringOtherApps: true)
            try? await Task.sleep(nanoseconds: 350_000_000)

            for (appearanceName, subfolder) in passes {
                NSApp.appearance = NSAppearance(named: appearanceName)
                let appearanceLabel = appearanceName == .aqua ? "light" : "dark"

                for shot in shots {
                    guard let entry = await captureShot(
                        shot,
                        preset: configuration.preset,
                        appearanceLabel: appearanceLabel,
                        subfolder: subfolder,
                        outputURL: outputURL,
                        fixtures: createdFixtures
                    ) else {
                        writeFailure("Timed out capturing \(shot.rawValue).", to: outputURL)
                        break
                    }
                    manifestEntries.append(entry)
                }
            }

            let manifest = Manifest(
                preset: configuration.preset.rawValue,
                appearance: configuration.appearance.rawValue,
                shots: manifestEntries
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            if let data = try? encoder.encode(manifest) {
                try? data.write(to: outputURL.appendingPathComponent("manifest.json"), options: .atomic)
            }
        } catch {
            writeFailure("Screenshot driver error: \(error.localizedDescription)", to: outputURL)
        }

        fixtures?.cleanup()
        try? Data().write(to: outputURL.appendingPathComponent("done"), options: .atomic)
        phase = .finished
        mainViewModel?.runState = .idle
        try? await Task.sleep(nanoseconds: 150_000_000)
        NSApp.terminate(nil)
    }

    private func writeFailure(_ message: String, to outputURL: URL) {
        let errorURL = outputURL.appendingPathComponent("error.txt")
        let data = Data((message + "\n").utf8)
        try? data.write(to: errorURL, options: .atomic)
    }

    private func selectedShots(for configuration: LauncherDevHooks.ScreenshotConfiguration) -> [ScreenshotShot] {
        let baseShots: [ScreenshotShot]
        switch configuration.preset {
        case .all:
            baseShots = ScreenshotShot.allCases
        case .site:
            baseShots = ScreenshotShot.allCases.filter { $0.siteFileName != nil }
        }

        guard !configuration.filterNames.isEmpty else {
            return baseShots
        }

        return baseShots.filter { shot in
            let rawLower = shot.rawValue.lowercased()
            let siteLower = shot.siteFileName?.lowercased() ?? ""
            return configuration.filterNames.contains { token in
                rawLower.contains(token) || (!siteLower.isEmpty && siteLower.contains(token))
            }
        }
    }

    private func appearancePasses(for appearance: LauncherDevHooks.ScreenshotAppearance) -> [(NSAppearance.Name, String?)] {
        switch appearance {
        case .dark:
            return [(.darkAqua, nil)]
        case .light:
            return [(.aqua, nil)]
        case .both:
            return [(.darkAqua, "dark"), (.aqua, "light")]
        }
    }

    private func captureShot(
        _ shot: ScreenshotShot,
        preset: LauncherDevHooks.ScreenshotPreset,
        appearanceLabel: String,
        subfolder: String?,
        outputURL: URL,
        fixtures: Fixtures
    ) async -> ManifestEntry? {
        guard let viewModel = mainViewModel, let mainWindow else {
            return nil
        }

        let fileName = "\(shot.fileStem(for: preset)).png"
        let relativeImagePath = subfolder.map { "\($0)/\(fileName)" } ?? fileName

        let targetWindow: NSWindow?
        switch shot.windowTarget {
        case .main:
            settingsWindow?.orderOut(nil)
            await dismissFilmModeSheetIfNeeded(on: mainWindow)
            configureMainWindowState(shot, viewModel: viewModel, fixtures: fixtures)
            mainWindow.title = AppBrand.name
            NSApp.activate(ignoringOtherApps: true)
            mainWindow.makeKeyAndOrderFront(nil)
            await waitForWindowFrameToSettle(mainWindow, extraFlushMs: 250)
            targetWindow = mainWindow

        case .mainWithFilmModeSheet:
            settingsWindow?.orderOut(nil)
            configureMainWindowState(.setupFilmMode, viewModel: viewModel, fixtures: fixtures)
            mainWindow.title = AppBrand.name
            NSApp.activate(ignoringOtherApps: true)
            mainWindow.makeKeyAndOrderFront(nil)
            await waitForWindowFrameToSettle(mainWindow, extraFlushMs: 200)
            setFilmModeSheetPresented?(true)
            let sheetAppeared = await waitUntil(timeoutSeconds: 3.0) {
                mainWindow.attachedSheet != nil
            }
            if !sheetAppeared {
                return nil
            }
            try? await Task.sleep(nanoseconds: 500_000_000)
            targetWindow = mainWindow

        case .settings(let tab):
            await dismissFilmModeSheetIfNeeded(on: mainWindow)
            configureSettingsState(shot)
            guard let resolvedSettingsWindow = await ensureSettingsWindow(excluding: mainWindow) else {
                return nil
            }
            settingsNavigationState.selectedTab = tab
            NSApp.activate(ignoringOtherApps: true)
            resolvedSettingsWindow.makeKeyAndOrderFront(nil)
            await waitForWindowFrameToSettle(resolvedSettingsWindow, extraFlushMs: 300)
            targetWindow = resolvedSettingsWindow
        }

        guard let captureWindow = targetWindow else {
            return nil
        }

        let captured = await performCaptureHandshake(
            window: captureWindow,
            relativeImagePath: relativeImagePath,
            outputURL: outputURL
        )

        if case .mainWithFilmModeSheet = shot.windowTarget {
            await dismissFilmModeSheetIfNeeded(on: mainWindow)
        }

        guard captured else {
            return nil
        }

        return ManifestEntry(
            shot: shot.rawValue,
            image: relativeImagePath,
            appearance: appearanceLabel,
            windowWidth: captureWindow.frame.width,
            windowHeight: captureWindow.frame.height,
            backingScaleFactor: captureWindow.backingScaleFactor
        )
    }

    private func ensureSettingsWindow(excluding mainWindow: NSWindow) async -> NSWindow? {
        if let settingsWindow {
            return settingsWindow
        }

        NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
        let appeared = await waitUntil(timeoutSeconds: 3.0) { [weak self] in
            guard let self else { return false }
            if self.settingsWindow != nil {
                return true
            }
            if let fallback = NSApp.windows.first(where: {
                $0 !== mainWindow && $0.isVisible && $0.attachedSheet == nil && $0.canBecomeKey
            }) {
                self.settingsWindow = fallback
                return true
            }
            return false
        }
        return appeared ? settingsWindow : nil
    }

    private func dismissFilmModeSheetIfNeeded(on mainWindow: NSWindow) async {
        setFilmModeSheetPresented?(false)
        guard mainWindow.attachedSheet != nil else {
            return
        }
        _ = await waitUntil(timeoutSeconds: 3.0) {
            mainWindow.attachedSheet == nil
        }
        try? await Task.sleep(nanoseconds: 200_000_000)
    }

    private func waitForWindowFrameToSettle(_ window: NSWindow, extraFlushMs: UInt64) async {
        var previousFrame = window.frame
        var stablePolls = 0
        let deadline = Date().addingTimeInterval(2.0)

        while Date() < deadline && stablePolls < 3 {
            try? await Task.sleep(nanoseconds: 100_000_000)
            let currentFrame = window.frame
            if abs(currentFrame.origin.x - previousFrame.origin.x) <= 0.5,
               abs(currentFrame.origin.y - previousFrame.origin.y) <= 0.5,
               abs(currentFrame.width - previousFrame.width) <= 0.5,
               abs(currentFrame.height - previousFrame.height) <= 0.5 {
                stablePolls += 1
            } else {
                stablePolls = 0
                previousFrame = currentFrame
            }
        }

        try? await Task.sleep(nanoseconds: extraFlushMs * 1_000_000)
    }

    private func waitUntil(timeoutSeconds: TimeInterval, predicate: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if predicate() {
                return true
            }
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        return predicate()
    }

    private func performCaptureHandshake(
        window: NSWindow,
        relativeImagePath: String,
        outputURL: URL
    ) async -> Bool {
        let targetURL = outputURL.appendingPathComponent(relativeImagePath)
        try? FileManager.default.createDirectory(
            at: targetURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        let payload: [String: Any] = [
            "window": window.windowNumber,
            "image": relativeImagePath,
        ]
        guard let requestData = try? JSONSerialization.data(withJSONObject: payload) else {
            return false
        }

        let requestURL = outputURL.appendingPathComponent("req-\(requestIndex).json")
        requestIndex += 1
        do {
            try requestData.write(to: requestURL, options: .atomic)
        } catch {
            return false
        }

        return await waitUntil(timeoutSeconds: 15.0) {
            FileManager.default.fileExists(atPath: targetURL.path)
        }
    }

    // MARK: - Scenario Configuration

    private func resetMainViewModel(_ viewModel: LauncherViewModel, fixtures: Fixtures) {
        cancelBackgroundTasks(on: viewModel)
        pathSchemeSettingsStore.applyTemplate(LauncherPathSchemeConfiguration.default.template)

        viewModel.screenshotSourceDisplayPath = Self.displaySourcePath
        viewModel.screenshotDestinationDisplayPath = Self.displayDestinationPath
        viewModel.sourcePath = fixtures.sourceURL.path
        viewModel.destinationPath = fixtures.destinationURL.path
        cancelBackgroundTasks(on: viewModel)

        viewModel.dropRejectedMessage = nil
        viewModel.failureReason = ""
        viewModel.receiptPath = ""
        viewModel.stagingPath = ""
        viewModel.createdDirectories = []
        viewModel.receiptErrors = []
        viewModel.filmModeState = .disabled
        viewModel.destinationPathSchemeState = .compatible
        viewModel.destinationSpaceState = .sufficient(availableBytes: 186_000_000_000)
        viewModel.plannedFolderTreeDisclosure = .collapsed
        viewModel.plannedFolderTreeState = .idle
        viewModel.showThroughputGraph = false
        viewModel.throughputTracker = LauncherThroughputTracker()
        viewModel.totalCopiedBytes = 0
        viewModel.totalVerifiedBytes = 0
        viewModel.finalizedCommittedCount = 0
        viewModel.finalizedDuplicateNotCopiedCount = 0
        viewModel.finalizedPhotoCount = 0
        viewModel.finalizedVideoCount = 0
        viewModel.finalizedAudioCount = 0
        viewModel.finalizedSidecarCount = 0
        viewModel.finalizedConflictsRenamedCount = 0
        viewModel.finalizedFilmModeExifSkippedCount = 0
        viewModel.finalizedLibraryFileHashChangedCount = 0
        viewModel.finalizedTotalDurationMs = nil
        viewModel.lastPreviewSummary = nil
        viewModel.currentFilePath = ""
        viewModel.scannedCandidateCount = 0
        viewModel.copiedCount = 0
        viewModel.bytesToCopy = 0
    }

    private func cancelBackgroundTasks(on viewModel: LauncherViewModel) {
        viewModel.sourceScanTask?.cancel()
        viewModel.sourceScanTask = nil
        viewModel.destinationSpaceCheckTask?.cancel()
        viewModel.destinationSpaceCheckTask = nil
        viewModel.destinationPathSchemeCheckTask?.cancel()
        viewModel.destinationPathSchemeCheckTask = nil
        viewModel.plannedFolderTreeTask?.cancel()
        viewModel.plannedFolderTreeTask = nil
    }

    private func configureMainWindowState(
        _ shot: ScreenshotShot,
        viewModel: LauncherViewModel,
        fixtures: Fixtures
    ) {
        resetMainViewModel(viewModel, fixtures: fixtures)
        let sampleSummary = makeSampleSummary(cameraCount: 3, sidecarCount: 3)

        switch shot {
        case .setupEmptySource:
            viewModel.sourcePath = ""
            cancelBackgroundTasks(on: viewModel)
            viewModel.runState = .idle
            viewModel.sourceScanState = .idle
            viewModel.statusMessage = "Choose a readable source to begin."

        case .setupReady:
            viewModel.runState = .ready
            viewModel.sourceScanState = .ready(sampleSummary)
            viewModel.statusMessage = "Import ready"

        case .setupPlannedTree:
            viewModel.runState = .ready
            viewModel.sourceScanState = .ready(sampleSummary)
            viewModel.statusMessage = "Import ready"
            viewModel.plannedFolderTreeState = .ready(makeSamplePlannedFolderTree())
            viewModel.plannedFolderTreeDisclosure = .expanded

        case .setupFilmMode:
            viewModel.runState = .ready
            viewModel.sourceScanState = .ready(makeSampleSummary(cameraCount: 2, sidecarCount: 1))
            viewModel.statusMessage = "Import ready"
            viewModel.filmModeState = .enabled(
                FilmModeOverride(
                    year: 2026,
                    month: 10,
                    camera: "Pentax K1000",
                    filmStock: "Kodak Portra 400",
                    iso: 400,
                    creator: nil,
                    copyright: nil
                )
            )

        case .setupFilmModeDayNotice:
            viewModel.runState = .ready
            viewModel.sourceScanState = .ready(makeSampleSummary(cameraCount: 2, sidecarCount: 1))
            viewModel.statusMessage = "Import ready"
            if let dayTemplate = try? FolderTemplate(canonicalString: "{YYYY}/{YYYY}-{MM}-{DD}/{camera_model}/{media_type}") {
                pathSchemeSettingsStore.applyTemplate(dayTemplate)
            }
            viewModel.filmModeState = .enabled(
                FilmModeOverride(
                    year: 2026,
                    month: 5,
                    camera: "Pentax K1000",
                    filmStock: "Kodak Portra 400",
                    iso: 400,
                    creator: nil,
                    copyright: nil
                )
            )

        case .setupLowSpaceBlocked:
            viewModel.runState = .ready
            viewModel.sourceScanState = .ready(makeSampleSummary(cameraCount: 2, sidecarCount: 0))
            viewModel.destinationSpaceState = .insufficient(
                DestinationSpaceChecker.InsufficientSpace(availableBytes: 420_000_000, requiredBytes: 1_540_000_000),
                overrideAccepted: false
            )

        case .setupSchemeMismatch:
            viewModel.runState = .ready
            viewModel.sourceScanState = .ready(makeSampleSummary(cameraCount: 2, sidecarCount: 0))
            viewModel.destinationPathSchemeState = .mismatch(
                archiveScheme: ImportPathScheme.default.receiptPathSchemeString,
                parsedArchiveScheme: .default,
                chosenScheme: ImportPathScheme(
                    chronologicalLayout: .yearMonthNested,
                    includeCameraFolder: false,
                    splitPhotoCompression: true
                ).receiptPathSchemeString,
                historyContainsMultipleSchemes: true,
                resolution: .pending
            )

        case .setupEmptyMedia:
            viewModel.runState = .ready
            viewModel.statusMessage = "Import ready"
            viewModel.sourceScanState = .ready(
                LauncherSourceScopeSummary(itemCount: 0, photoCount: 0, videoCount: 0, totalBytes: 0)
            )

        case .setupUnreadableSource:
            viewModel.sourcePath = fixtures.rootURL.appendingPathComponent("UNREADABLE_CARD").path
            cancelBackgroundTasks(on: viewModel)
            viewModel.runState = .idle
            viewModel.sourceScanState = .failed("Source must be a readable folder.")
            viewModel.statusMessage = "Source must be a readable folder."

        case .setupRouteError:
            viewModel.destinationPath = fixtures.rootURL.appendingPathComponent("READONLY_DEST").path
            cancelBackgroundTasks(on: viewModel)
            viewModel.runState = .idle
            viewModel.sourceScanState = .ready(makeSampleSummary(cameraCount: 2))
            viewModel.destinationSpaceState = .unchecked
            viewModel.statusMessage = "Destination must be a writable folder."

        case .importingCopyActivity:
            viewModel.runState = .running(stopRequested: false)
            viewModel.latestCorePhase = .copy
            viewModel.currentPhase = .copy
            viewModel.scannedCandidateCount = 48
            viewModel.copiedCount = 18
            viewModel.bytesToCopy = 1_200_000_000
            viewModel.runStartedAt = Date().addingTimeInterval(-8)
            viewModel.currentFilePath = "\(Self.displaySourcePath)/DCIM/100SONY/DSC00018.ARW"
            seedThroughputTelemetry(on: viewModel, finalized: false)
            viewModel.showThroughputGraph = true

        case .completeFresh:
            viewModel.runState = .succeeded(idempotentRerun: false)
            viewModel.createdDirectories = [fixtures.finalMediaURL.path]
            viewModel.receiptPath = fixtures.receiptURL.path
            viewModel.finalizedCommittedCount = 24
            viewModel.finalizedDuplicateNotCopiedCount = 2
            viewModel.finalizedPhotoCount = 20
            viewModel.finalizedVideoCount = 3
            viewModel.finalizedAudioCount = 1
            viewModel.finalizedSidecarCount = 3
            viewModel.finalizedConflictsRenamedCount = 1
            viewModel.scannedTotalBytes = 1_420_000_000
            viewModel.finalizedTotalDurationMs = 12_200
            viewModel.lastPreviewSummary = sampleSummary
            seedThroughputTelemetry(on: viewModel, finalized: true)
            viewModel.showThroughputGraph = true

        case .completeIdempotent:
            viewModel.runState = .succeeded(idempotentRerun: true)
            viewModel.createdDirectories = []
            viewModel.receiptPath = fixtures.receiptURL.path
            viewModel.finalizedCommittedCount = 0
            viewModel.finalizedDuplicateNotCopiedCount = 12
            viewModel.scannedTotalBytes = 640_000_000
            viewModel.finalizedTotalDurationMs = 1_200

        case .completeWarnings:
            viewModel.runState = .succeeded(idempotentRerun: false)
            viewModel.createdDirectories = [fixtures.finalMediaURL.path]
            viewModel.receiptPath = fixtures.receiptURL.path
            viewModel.finalizedCommittedCount = 8
            viewModel.finalizedDuplicateNotCopiedCount = 1
            viewModel.finalizedPhotoCount = 4
            viewModel.finalizedVideoCount = 4
            viewModel.scannedTotalBytes = 480_000_000
            viewModel.finalizedTotalDurationMs = 4_000
            viewModel.lastPreviewSummary = makeSampleSummary(cameraCount: 2)
            viewModel.receiptErrors = [
                ReceiptErrorItem(
                    eventIndex: 1,
                    phase: .scan,
                    message: "File is not readable",
                    paths: [
                        "\(Self.displaySourcePath)/DCIM/IMG_0001.DNG",
                        "\(Self.displaySourcePath)/DCIM/IMG_0002.DNG",
                        "\(Self.displaySourcePath)/DCIM/IMG_0003.DNG",
                    ]
                ),
            ]

        case .stopped:
            viewModel.runState = .failed(stoppedByUser: true)
            viewModel.receiptPath = fixtures.receiptURL.path
            viewModel.stagingPath = fixtures.stagingURL.path
            seedThroughputTelemetry(on: viewModel, finalized: true, includeVerify: false)
            viewModel.showThroughputGraph = true

        case .failed:
            viewModel.runState = .failed(stoppedByUser: false)
            viewModel.failureReason = "Destination has insufficient free space: need 5.5 GB (5.2 GB of media + 262 MB safety margin), but only 1.8 GB available."
            viewModel.receiptPath = fixtures.receiptURL.path
            viewModel.stagingPath = fixtures.stagingURL.path

        case .sheetFilmMode,
             .settingsPaths,
             .settingsPathsCustom,
             .settingsCameraLabelsDisabled,
             .settingsCameraLabelsEnabled:
            break
        }
    }

    private func configureSettingsState(_ shot: ScreenshotShot) {
        switch shot {
        case .settingsPaths:
            pathSchemeSettingsStore.applyTemplate(LauncherPathSchemeConfiguration.default.template)

        case .settingsPathsCustom:
            pathSchemeSettingsStore.applyTemplate(LauncherPathSchemeConfiguration.default.template)
            pathSchemeSettingsStore.draftConfiguration = LauncherPathSchemeConfiguration(
                chronologicalLayout: .yearOnly,
                includeCameraFolder: false,
                splitPhotoCompression: false
            )

        case .settingsCameraLabelsDisabled:
            cameraCatalogStore.setEnabled(false)

        case .settingsCameraLabelsEnabled:
            cameraCatalogStore.setEnabled(true)
            cameraCatalogStore.save(code: "AC006", name: "Osmo Action 6")
            cameraCatalogStore.save(code: "ILCE-7M4", name: "Sony A7 IV")
            cameraCatalogStore.updateDetectedCameras(from: [
                LauncherSourceCameraSummary(label: "ilce-7m4", fileCount: 14, rawModelCode: "ILCE-7M4"),
                LauncherSourceCameraSummary(label: "dc-g9", fileCount: 6, rawModelCode: "DC-G9"),
                LauncherSourceCameraSummary(label: "x100vi", fileCount: 9, rawModelCode: "X100VI"),
            ])

        case .setupEmptySource,
             .setupReady,
             .setupPlannedTree,
             .setupFilmMode,
             .setupFilmModeDayNotice,
             .setupLowSpaceBlocked,
             .setupSchemeMismatch,
             .setupEmptyMedia,
             .setupUnreadableSource,
             .setupRouteError,
             .importingCopyActivity,
             .completeFresh,
             .completeIdempotent,
             .completeWarnings,
             .stopped,
             .failed,
             .sheetFilmMode:
            break
        }
    }

    private func makeSampleSummary(cameraCount: Int, sidecarCount: Int = 2) -> LauncherSourceScopeSummary {
        let baseDate = Date(timeIntervalSince1970: 1_785_000_000)
        let endDate = baseDate.addingTimeInterval(3 * 86_400)
        let samples = [
            ("sony-a7iv", "ILCE-7M4", 16),
            ("fuji-x100vi", "X100VI", 9),
            ("lumix-g9", "DC-G9", 4),
        ]
        let cameras = samples.prefix(max(cameraCount, 0)).map { label, code, count in
            LauncherSourceCameraSummary(label: label, fileCount: count, rawModelCode: code)
        }
        return LauncherSourceScopeSummary(
            itemCount: 29,
            photoCount: 24,
            videoCount: 4,
            audioCount: 1,
            sidecarCount: sidecarCount,
            totalBytes: 1_420_000_000,
            unsortedCount: 0,
            errorCount: 0,
            warningCount: 0,
            cameraEntries: Array(cameras),
            captureDateRangeStart: baseDate,
            captureDateRangeEnd: endDate
        )
    }

    private func makeSamplePlannedFolderTree() -> LauncherPlannedFolderTree {
        let rows: [LauncherPlannedFolderTreeRow] = [
            LauncherPlannedFolderTreeRow(
                id: "dir:2026",
                name: "2026",
                depth: 0,
                kind: .folder(fileCount: 29, totalBytes: 1_420_000_000, renamedCount: 1, existingMatchCount: 2)
            ),
            LauncherPlannedFolderTreeRow(
                id: "dir:2026/202610",
                name: "202610",
                depth: 1,
                kind: .folder(fileCount: 29, totalBytes: 1_420_000_000, renamedCount: 1, existingMatchCount: 2)
            ),
            LauncherPlannedFolderTreeRow(
                id: "dir:2026/202610/sony-a7iv",
                name: "sony-a7iv",
                depth: 2,
                kind: .folder(fileCount: 16, totalBytes: 980_000_000, renamedCount: 1, existingMatchCount: 1)
            ),
            LauncherPlannedFolderTreeRow(
                id: "file:2026/202610/sony-a7iv/DSC00412.ARW",
                name: "DSC00412.ARW",
                depth: 3,
                kind: .file(symbolName: "photo", sizeBytes: 62_400_000, outcome: .new)
            ),
            LauncherPlannedFolderTreeRow(
                id: "file:2026/202610/sony-a7iv/DSC00413.ARW",
                name: "DSC00413.ARW",
                depth: 3,
                kind: .file(symbolName: "photo", sizeBytes: 61_800_000, outcome: .renamed(suffix: 1))
            ),
            LauncherPlannedFolderTreeRow(
                id: "file:2026/202610/sony-a7iv/DSC00414.ARW",
                name: "DSC00414.ARW",
                depth: 3,
                kind: .file(symbolName: "photo", sizeBytes: 63_100_000, outcome: .existingFile)
            ),
            LauncherPlannedFolderTreeRow(
                id: "dir:2026/202610/fuji-x100vi",
                name: "fuji-x100vi",
                depth: 2,
                kind: .folder(fileCount: 9, totalBytes: 340_000_000, renamedCount: 0, existingMatchCount: 1)
            ),
            LauncherPlannedFolderTreeRow(
                id: "file:2026/202610/fuji-x100vi/DSCF1024.RAF",
                name: "DSCF1024.RAF",
                depth: 3,
                kind: .file(symbolName: "photo", sizeBytes: 42_500_000, outcome: .new)
            ),
        ]
        return LauncherPlannedFolderTree(
            totalFileCount: 29,
            totalBytes: 1_420_000_000,
            stageAndCommitCount: 27,
            renamedCount: 1,
            existingMatchCount: 2,
            rows: rows
        )
    }

    private func seedThroughputTelemetry(
        on viewModel: LauncherViewModel,
        finalized: Bool,
        includeVerify: Bool = true
    ) {
        var tracker = LauncherThroughputTracker()
        let start = finalized
            ? Date(timeIntervalSince1970: 1_785_000_000)
            : Date().addingTimeInterval(-5.5)
        tracker.enterPhase(.copy, at: start)

        var copied: Int64 = 0
        var lastCopyTimestamp = start
        for second in 1...6 {
            copied += 85_000_000 + Int64(second * 5_000_000)
            let timestamp = start.addingTimeInterval(TimeInterval(second))
            tracker.recordCopiedBytes(copied, at: timestamp)
            tracker.recordTick(at: timestamp)
            lastCopyTimestamp = timestamp
        }

        if finalized {
            if includeVerify {
                let verifyStart = start.addingTimeInterval(6.5)
                tracker.enterPhase(.verify, at: verifyStart)
                var verified: Int64 = 0
                var lastVerifyTimestamp = verifyStart
                for step in 1...5 {
                    verified += copied / 5
                    let timestamp = verifyStart.addingTimeInterval(TimeInterval(step))
                    tracker.recordVerifiedBytes(min(copied, verified), at: timestamp)
                    tracker.recordTick(at: timestamp)
                    lastVerifyTimestamp = timestamp
                }
                tracker.finalize(at: lastVerifyTimestamp, copyDurationMs: 6_500, verifyDurationMs: 5_700)
            } else {
                tracker.finalize(at: lastCopyTimestamp, copyDurationMs: 6_000)
            }
        }

        viewModel.throughputTracker = tracker
        viewModel.totalCopiedBytes = tracker.totalCopiedBytes
        viewModel.totalVerifiedBytes = tracker.totalVerifiedBytes
    }
}

private struct LauncherScreenshotDriverKey: EnvironmentKey {
    static let defaultValue: LauncherScreenshotDriver? = nil
}

extension EnvironmentValues {
    var screenshotDriver: LauncherScreenshotDriver? {
        get { self[LauncherScreenshotDriverKey.self] }
        set { self[LauncherScreenshotDriverKey.self] = newValue }
    }
}
#endif
