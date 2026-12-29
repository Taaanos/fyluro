import AppKit
import Combine
import Foundation
import FyluroCore
import FyluroEngine
import SwiftUI

struct LauncherPlanOutcome: Equatable {
    let stageAndCommitCount: Int
    let duplicateCount: Int
    let bytesToCopy: Int64
}

@MainActor
final class LauncherViewModel: ObservableObject {
    @Published var sourcePath = "" {
        didSet {
            handlePathInputChanged(sourceChanged: true)
        }
    }

    @Published var destinationPath = "" {
        didSet {
            handlePathInputChanged(sourceChanged: false)
            rememberDestinationIfNeeded()
        }
    }

    @Published var outputText = ""
    @Published var currentPhase: LauncherPhase = .idle
    @Published var runState: LauncherRunState = .idle {
        didSet {
            guard oldValue != runState else { return }
            logDevState(
                event: "run_state",
                fields: [
                    "run_state": Self.devLogLabel(for: runState),
                    "ui_state": Self.devLogLabel(for: uiState),
                    "phase": currentPhase.rawValue,
                    "receipt_path": receiptPath,
                ]
            )
        }
    }
    @Published var statusMessage = "Choose source and destination to begin."
    @Published var dropRejectedMessage: String?
    @Published var receiptPath = ""
    @Published var stagingPath = ""
    @Published var failureReason = ""
    @Published var progressCounters = LauncherProgressCounters()
    @Published var currentFilePath = ""
    @Published var finalizedCommittedCount = 0
    @Published var finalizedDuplicateNotCopiedCount = 0
    @Published var finalizedFilmModeExifSkippedCount = 0
    @Published var finalizedLibraryFileHashChangedCount = 0
    @Published var finalizedPhotoCount = 0
    @Published var finalizedVideoCount = 0
    @Published var finalizedAudioCount = 0
    @Published var finalizedSidecarCount = 0
    @Published var finalizedConflictsRenamedCount = 0
    @Published var finalizedTotalDurationMs: Int?
    @Published var ejectState: LauncherEjectState = .unavailable
    @Published var scannedPhotoCount = 0
    @Published var scannedVideoCount = 0
    @Published var scannedAudioCount = 0
    @Published var scannedTotalBytes: Int64 = 0
    @Published var scannedFilesCheckedCount = 0
    @Published var scannedCheckedBytes: Int64 = 0
    @Published var planFilesCheckedCount = 0
    @Published var planTotalFilesCount = 0
    @Published var planDuplicatesFoundCount = 0
    @Published var planBytesCheckedExisting: Int64 = 0
    @Published var planOutcome: LauncherPlanOutcome?
    @Published var receiptErrors: [ReceiptErrorItem] = []
    @Published var createdDirectories: [String] = []
    @Published var sourceScanState: LauncherSourceScanState = .idle {
        didSet {
            guard oldValue != sourceScanState else { return }
            switch sourceScanState {
            case .idle, .scanning:
                break
            case .ready(let summary):
                logDevState(
                    event: "source_scan",
                    fields: [
                        "state": "ready",
                        "photo_count": String(summary.photoCount),
                        "video_count": String(summary.videoCount),
                        "audio_count": String(summary.audioCount),
                    ]
                )
            case .failed(let reason):
                logDevState(
                    event: "source_scan",
                    fields: [
                        "state": "failed",
                        "reason": reason,
                    ]
                )
            }
        }
    }
    @Published var destinationSpaceState: LauncherDestinationSpaceState = .unchecked
    @Published var destinationPathSchemeState: LauncherDestinationPathSchemeState = .unchecked {
        didSet {
            guard oldValue != destinationPathSchemeState else { return }
            scheduleDestinationSpaceCheckIfNeeded()
            schedulePlannedFolderTreeIfNeeded()
        }
    }
    @Published var plannedFolderTreeDisclosure: LauncherDisclosureState = .collapsed
    @Published var plannedFolderTreeState: LauncherPlannedFolderTreeState = .idle
    @Published var filmModeState: LauncherFilmModeState = .disabled {
        didSet {
            guard oldValue != filmModeState else { return }
            logDevState(
                event: "film_mode",
                fields: [
                    "state": Self.devLogLabel(for: filmModeState),
                ]
            )
            scheduleDestinationSpaceCheckIfNeeded()
            schedulePlannedFolderTreeIfNeeded()
        }
    }
    @Published var throughputTracker = LauncherThroughputTracker()
    @Published var showThroughputGraph: Bool = false {
        didSet {
            userDefaults.set(showThroughputGraph, forKey: Self.showThroughputGraphDefaultsKey)
        }
    }

    static let showThroughputGraphDefaultsKey = "fyluro.launcher.throughputGraph.visible"

    var filmModeEnabled: Bool {
        filmModeState.isEnabled
    }

    var filmModeConfiguration: FilmModeOverride? {
        filmModeState.configuration
    }

    var uiState: LauncherUIState {
        get { runState.uiState }
        set {
            switch newValue {
            case .idle:
                runState = .idle
            case .ready:
                runState = .ready
            case .running:
                if case .running = runState { break }
                runState = .running(stopRequested: false)
            case .success:
                if case .succeeded = runState { break }
                runState = .succeeded(idempotentRerun: false)
            case .failure:
                if case .failed = runState { break }
                runState = .failed(stoppedByUser: false)
            }
        }
    }

    var wasStoppedByUser: Bool {
        if case .failed(stoppedByUser: true) = runState {
            return true
        }
        return false
    }

    var idempotentRerunDetected: Bool {
        if case .succeeded(idempotentRerun: true) = runState {
            return true
        }
        return false
    }

    var scannedCandidateCount: Int {
        get { progressCounters.scannedCandidateCount }
        set { progressCounters.scannedCandidateCount = newValue }
    }

    var plannedStageAndCommitCount: Int {
        get { progressCounters.plannedStageAndCommitCount }
        set { progressCounters.plannedStageAndCommitCount = newValue }
    }

    var duplicateNotCopiedCount: Int {
        get { progressCounters.duplicateNotCopiedCount }
        set { progressCounters.duplicateNotCopiedCount = newValue }
    }

    var copiedCount: Int {
        get { progressCounters.copiedCount }
        set { progressCounters.copiedCount = newValue }
    }

    var verifiedCount: Int {
        get { progressCounters.verifiedCount }
        set { progressCounters.verifiedCount = newValue }
    }

    var committedCount: Int {
        get { progressCounters.committedCount }
        set { progressCounters.committedCount = newValue }
    }

    var destinationSpaceCheck: DestinationSpaceChecker.CheckOutcome? {
        destinationSpaceState.checkOutcome
    }

    var destinationSpaceOverrideAccepted: Bool {
        destinationSpaceState.isOverrideAccepted
    }

    static let captureDateRangeDayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("MMMd")
        return formatter
    }()

    static let captureDateRangeDayYearFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("MMMdyyyy")
        return formatter
    }()

    let sourceDefaulting: LauncherSourceDefaulting
    let destinationDefaulting: LauncherDestinationDefaulting
    let destinationRemembering: LauncherDestinationRemembering
    let pathSchemeSettingsStore: LauncherPathSchemeSettingsStore
    let pathSchemeInspector: any ArchivePathSchemeInspecting
    let destinationPathSchemeCache: any LauncherDestinationPathSchemeCaching
    let cameraLabelsPreference: any LauncherCameraLabelsPreferring
    let autoEjectPreference: any LauncherAutoEjectPreferring
    let volumeEjector: any VolumeEjecting
    let filmModeRemembering: LauncherFilmModeRemembering
    let sourceScanner: any LauncherSourceScanning
    let finderOpening: any LauncherFinderOpening
    let bookmarkStore: any LauncherSecurityScopedBookmarking
    let userDefaults: UserDefaults
    let devHooksState: LauncherDevHooks.State
    let appLogger: LauncherAppLogger
    private let workspaceNotificationCenter: NotificationCenter
    private var workspaceObservers: [NSObjectProtocol] = []
    let ingestRunnerFactory: (IngestRequest, (any SourceScanMetadataCaching)?) -> IngestRunHandle
    weak var windowCoordinator: LauncherMainWindowCoordinator?
    var activeRun: IngestRunHandle?
    var ingestTask: Task<Void, Never>?
    var ejectTask: Task<Void, Never>?
    var ejectGeneration: Int = 0
    var finalizedErrorCount = 0
    var finalizedCandidateCount = 0
    var finalizedDryRun = false
    var finalizedStatus = ""
    @Published var pdfSummaryPath = ""
    var parsedResult: LauncherRunResult?
    var latestCorePhase: LauncherPhase = .idle
    var seenErrorEventIndexes: Set<Int> = []
    var bytesToCopy: Int64 = 0
    var copiedBytesByPath: [String: Int64] = [:]
    var verifiedBytesByPath: [String: Int64] = [:]
    var totalCopiedBytes: Int64 = 0
    var totalVerifiedBytes: Int64 = 0
    var throughputTickTask: Task<Void, Never>?
    var runStartedAt: Date?
    var planPhaseStartedAt: Date?
    var transferPhaseStartedAt: Date?
    var planHighWaterProgressFraction: Double = 0
    var lastProgressEventAt: Date?
    var sawFinishedEvent = false
    var sourceScanTask: Task<Void, Never>?
    var destinationSpaceCheckTask: Task<Void, Never>?
    var destinationPathSchemeCheckTask: Task<Void, Never>?
    var plannedFolderTreeTask: Task<Void, Never>?
    var lastRunPathScheme: ImportPathScheme?
    private var pathSchemeSettingsObserver: AnyCancellable?
    var lastDestinationSpaceCheckedPath = ""
    var hasPreparedLaunchDefaults = false
    var lastPreviewSummary: LauncherSourceScopeSummary?
    var lastPreviewPreparation: IngestPreparation?
    var previewMetadataCache: (any SourceScanMetadataCaching)?
    #if FYLURO_DEV_HOOKS
    @Published var screenshotSourceDisplayPath: String?
    @Published var screenshotDestinationDisplayPath: String?
    #endif

    init(
        sourceDefaulting: LauncherSourceDefaulting = LauncherSourceAutoPicker(),
        destinationRemembering: LauncherDestinationRemembering? = nil,
        destinationDefaulting: LauncherDestinationDefaulting? = nil,
        pathSchemeSettingsStore: LauncherPathSchemeSettingsStore? = nil,
        pathSchemeInspector: any ArchivePathSchemeInspecting = ArchivePathSchemeInspector(),
        destinationPathSchemeCache: (any LauncherDestinationPathSchemeCaching)? = nil,
        filmModeRemembering: LauncherFilmModeRemembering? = nil,
        sourceScanner: any LauncherSourceScanning = LauncherSharedSourceScanner(),
        cameraLabelsPreference: (any LauncherCameraLabelsPreferring)? = nil,
        autoEjectPreference: (any LauncherAutoEjectPreferring)? = nil,
        volumeEjector: any VolumeEjecting = LauncherWorkspaceVolumeEjector(),
        finderOpening: any LauncherFinderOpening = LauncherFinderWorkspace(),
        bookmarkStore: (any LauncherSecurityScopedBookmarking)? = nil,
        userDefaults: UserDefaults = .standard,
        devHooksState: LauncherDevHooks.State = LauncherDevHooks.current(),
        appLogger: LauncherAppLogger = LauncherAppLogger(),
        workspaceNotificationCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
        ingestRunnerFactory: ((IngestRequest, (any SourceScanMetadataCaching)?) -> IngestRunHandle)? = nil
    ) {
        let resolvedDestinationRemembering = destinationRemembering ?? LauncherDestinationMemory(userDefaults: userDefaults)
        let resolvedPathSchemeStore = pathSchemeSettingsStore ?? LauncherPathSchemeSettingsStore(
            pathSchemeRemembering: LauncherPathSchemeMemory(userDefaults: userDefaults)
        )
        let resolvedFilmModeRemembering = filmModeRemembering ?? LauncherFilmModeMemory(userDefaults: userDefaults)
        let resolvedCameraLabelsPreference = cameraLabelsPreference ?? LauncherCameraLabelsPreference(userDefaults: userDefaults)
        let resolvedAutoEjectPreference = autoEjectPreference ?? LauncherAutoEjectPreference(userDefaults: userDefaults)
        let resolvedBookmarkStore = bookmarkStore ?? LauncherSecurityScopedBookmarkStore(userDefaults: userDefaults)

        self.userDefaults = userDefaults
        self.devHooksState = devHooksState
        self.sourceDefaulting = sourceDefaulting
        self.destinationRemembering = resolvedDestinationRemembering
        self.destinationDefaulting = destinationDefaulting ?? LauncherDestinationAutoPicker(memory: resolvedDestinationRemembering)
        self.pathSchemeSettingsStore = resolvedPathSchemeStore
        self.pathSchemeInspector = pathSchemeInspector
        self.destinationPathSchemeCache = destinationPathSchemeCache ?? LauncherDestinationPathSchemePlistCache(
            fileURL: LauncherDestinationPathSchemeCacheLocation.fileURL(devHooksState: devHooksState)
        )
        self.filmModeRemembering = resolvedFilmModeRemembering
        self.sourceScanner = sourceScanner
        self.cameraLabelsPreference = resolvedCameraLabelsPreference
        self.autoEjectPreference = resolvedAutoEjectPreference
        self.volumeEjector = volumeEjector
        self.finderOpening = finderOpening
        self.bookmarkStore = resolvedBookmarkStore
        self.workspaceNotificationCenter = workspaceNotificationCenter
        self.appLogger = appLogger
        self.ingestRunnerFactory = ingestRunnerFactory ?? { request, metadataCache in
            IngestSession.begin(
                request: request,
                logger: appLogger,
                previewMetadataCache: metadataCache
            )
        }
        self.showThroughputGraph = userDefaults.bool(forKey: Self.showThroughputGraphDefaultsKey)
        startObservingWorkspaceMountNotifications()
        pathSchemeSettingsObserver = resolvedPathSchemeStore.$appliedConfiguration
            .dropFirst()
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.objectWillChange.send()
                    self?.scheduleDestinationSpaceCheckIfNeeded()
                    self?.scheduleDestinationPathSchemeCheckIfNeeded()
                    self?.schedulePlannedFolderTreeIfNeeded()
                }
            }
    }

    func logDevState(event: String, fields: [String: String] = [:]) {
        LauncherDevHooks.appendStateLog(event: event, fields: fields, state: devHooksState)
    }

    static func devLogLabel(for state: LauncherRunState) -> String {
        switch state {
        case .idle:
            return "idle"
        case .ready:
            return "ready"
        case .running(stopRequested: false):
            return "running"
        case .running(stopRequested: true):
            return "stopping"
        case .succeeded(idempotentRerun: false):
            return "succeeded"
        case .succeeded(idempotentRerun: true):
            return "succeeded_idempotent"
        case .failed(stoppedByUser: false):
            return "failed"
        case .failed(stoppedByUser: true):
            return "stopped_by_user"
        }
    }

    static func devLogLabel(for state: LauncherUIState) -> String {
        switch state {
        case .idle:
            return "idle"
        case .ready:
            return "ready"
        case .running:
            return "running"
        case .success:
            return "success"
        case .failure:
            return "failure"
        }
    }

    static func devLogLabel(for state: LauncherFilmModeState) -> String {
        switch state {
        case .disabled:
            return "disabled"
        case .enabled:
            return "enabled"
        }
    }

    func applyFilmMode(_ override: FilmModeOverride) {
        filmModeState = .enabled(override)
        filmModeRemembering.recordApplied(
            camera: override.camera,
            filmStock: override.filmStock,
            iso: override.iso,
            creator: override.creator,
            copyright: override.copyright,
            lens: override.lens,
            scannerSetup: override.scannerSetup
        )
    }

    func disableFilmMode() {
        filmModeState = .disabled
    }

    private func startObservingWorkspaceMountNotifications() {
        let mountNames: [Notification.Name] = [
            NSWorkspace.didMountNotification,
            NSWorkspace.didUnmountNotification,
        ]
        for name in mountNames {
            let token = workspaceNotificationCenter.addObserver(
                forName: name,
                object: nil,
                queue: nil
            ) { [weak self] notification in
                if Thread.isMainThread {
                    MainActor.assumeIsolated {
                        self?.handleWorkspaceMountNotification(notification)
                    }
                } else {
                    Task { @MainActor [weak self] in
                        self?.handleWorkspaceMountNotification(notification)
                    }
                }
            }
            workspaceObservers.append(token)
        }
    }

    deinit {
        activeRun?.cancel()
        ingestTask?.cancel()
        ejectTask?.cancel()
        throughputTickTask?.cancel()
        sourceScanTask?.cancel()
        destinationSpaceCheckTask?.cancel()
        destinationPathSchemeCheckTask?.cancel()
        plannedFolderTreeTask?.cancel()
        pathSchemeSettingsObserver?.cancel()
        for observer in workspaceObservers {
            workspaceNotificationCenter.removeObserver(observer)
        }
    }
}

extension LauncherViewModel: LauncherActiveImportControlling {
    var hasActiveImport: Bool {
        if case .running = runState {
            return activeRun != nil
        }
        return false
    }

    func requestStopActiveImport() {
        stopIngest()
    }
}
