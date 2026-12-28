import Foundation
import FyluroCore

final class CancellationFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return value
    }

    func cancel() {
        lock.lock(); defer { lock.unlock() }
        value = true
    }
}

final class CopyProgressThrottle: @unchecked Sendable {
    private let lock = NSLock()
    private var lastEmitAt = Date.distantPast
    private var lastBytesByPath: [String: Int64] = [:]

    private let minInterval: TimeInterval = 0.1
    private let minBytes: Int64 = 8 * 1_048_576

    func shouldEmit(path: String, bytesCopied: Int64, expectedBytes: Int64) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if bytesCopied >= expectedBytes {
            lastBytesByPath[path] = bytesCopied
            lastEmitAt = Date()
            return true
        }
        let now = Date()
        let last = lastBytesByPath[path] ?? 0
        if now.timeIntervalSince(lastEmitAt) >= minInterval || bytesCopied - last >= minBytes {
            lastBytesByPath[path] = bytesCopied
            lastEmitAt = now
            return true
        }
        return false
    }
}

// Guarded by NSLock so concurrent reader threads in PreCopyDuplicateChecker can safely check throttle state.
final class PlanProgressThrottle: @unchecked Sendable {
    private let lock = NSLock()
    private let minInterval: TimeInterval
    private let minBytes: Int64
    private var lastEmitAt = Date.distantPast
    private var lastBytesChecked: Int64 = 0
    private var emittedFinal = false

    init(minInterval: TimeInterval, minBytes: Int64) {
        self.minInterval = minInterval
        self.minBytes = minBytes
    }

    func shouldEmit(snapshot: PlanProgressSnapshot) -> Bool {
        lock.lock()
        defer { lock.unlock() }

        let now = Date()
        if snapshot.totalFiles > 0, snapshot.filesChecked >= snapshot.totalFiles {
            if emittedFinal {
                return false
            }
            emittedFinal = true
            lastBytesChecked = snapshot.bytesCheckedExisting
            lastEmitAt = now
            return true
        }

        if now.timeIntervalSince(lastEmitAt) >= minInterval
            || snapshot.bytesCheckedExisting - lastBytesChecked >= minBytes
        {
            lastBytesChecked = snapshot.bytesCheckedExisting
            lastEmitAt = now
            return true
        }
        return false
    }
}

public enum IngestPreflightError: LocalizedError, Equatable, Sendable {
    case overlappingPaths(source: String, destination: String, relation: DirectoryPathRelation)
    case pathSchemeMismatch(
        archiveScheme: String,
        parsedArchiveScheme: ImportPathScheme?,
        chosenScheme: String,
        historyContainsMultipleSchemes: Bool
    )
    case unreadableReceipts(unreadableFiles: [String])
    case destinationLocked(destination: String)

    public var errorDescription: String? {
        switch self {
        case .overlappingPaths(let source, let destination, let relation):
            return DirectoryPathPairAnalysis(
                sourcePath: source,
                destinationPath: destination,
                relation: relation
            ).overlapMessage
        case .pathSchemeMismatch(let archiveScheme, let parsedArchiveScheme, let chosenScheme, let historyContainsMultipleSchemes):
            let archiveLabel = parsedArchiveScheme?.displayLabel ?? archiveScheme
            let chosenLabel = ImportPathScheme.parseReceiptPathSchemeString(chosenScheme)?.displayLabel ?? chosenScheme
            var lines: [String] = [
                "Destination path scheme mismatch.",
                "Archive scheme: \(archiveLabel)",
                "Chosen scheme: \(chosenLabel)",
                "Duplicate detection is path-scoped, so using a different scheme will copy existing files to new paths.",
            ]
            if historyContainsMultipleSchemes {
                lines.append("Note: earlier archive receipts also contain another scheme.")
            }
            if let parsedArchiveScheme {
                if let matchingFlags = parsedArchiveScheme.cliMatchingArguments {
                    if matchingFlags.isEmpty {
                        lines.append("To match the archive, use the default path scheme flags.")
                    } else {
                        lines.append("To match the archive, pass: \(matchingFlags.joined(separator: " "))")
                    }
                    lines.append("To override for this run only, pass --allow-path-scheme-change.")
                } else {
                    lines.append("This archive uses an app-only custom folder scheme. Open Fyluro.app to match it, or pass --allow-path-scheme-change to override for this run only.")
                }
            } else {
                lines.append("To override for this run only, pass --allow-path-scheme-change.")
            }
            return lines.joined(separator: "\n")
        case .unreadableReceipts(let unreadableFiles):
            let preview = unreadableFiles.prefix(5).joined(separator: ", ")
            let suffix = unreadableFiles.count > 5 ? " (and \(unreadableFiles.count - 5) more)" : ""
            return "Cannot verify the archive path scheme because _ingest_receipts/ contains unreadable receipt files: \(preview)\(suffix). Pass --allow-path-scheme-change to proceed for this run only."
        case .destinationLocked(let destination):
            return "Another Fyluro import is already running for \(destination). Wait for it to finish before starting a new import."
        }
    }
}

public final class IngestSession: @unchecked Sendable {
    let request: IngestRequest
    let logger: any IngestLogging
    let faultInjection: IngestFaultInjection
    let previewMetadataCache: (any SourceScanMetadataCaching)?
    let destinationMediumDetector: any DestinationMediumDetecting
    let pathSchemeInspector: any ArchivePathSchemeInspecting

    var eventObserver: (@Sendable (IngestEvent) -> Void)?
    var destinationFileOpenerHooks: SafeDestinationFileOpener.Hooks = .system
    var stagingCopyFileDescriptorHooks: StagingCopyEngine.FileDescriptorHooks = .system

    var idleSleepAssertionManager: any IdleSleepAssertionManaging = SystemIdleSleepAssertionManager()
    var destinationLockManager: any DestinationIngestLocking = SystemDestinationIngestLockManager()

    private let cancellation = CancellationFlag()

    public init(
        request: IngestRequest,
        logger: any IngestLogging,
        faultInjection: IngestFaultInjection = .fromEnvironment(),
        previewMetadataCache: (any SourceScanMetadataCaching)? = nil,
        destinationMediumDetector: any DestinationMediumDetecting = IOKitDestinationMediumDetector(),
        pathSchemeInspector: any ArchivePathSchemeInspecting = ArchivePathSchemeInspector(),
        eventObserver: (@Sendable (IngestEvent) -> Void)? = nil
    ) {
        self.request = request
        self.logger = logger
        self.faultInjection = faultInjection
        self.previewMetadataCache = previewMetadataCache
        self.destinationMediumDetector = destinationMediumDetector
        self.pathSchemeInspector = pathSchemeInspector
        self.eventObserver = eventObserver
    }

    public func cancel() {
        cancellation.cancel()
    }

    var isCancelled: Bool { cancellation.isCancelled }

    func emit(_ event: IngestEvent) {
        eventObserver?(event)
    }

    func throwIfCancelled(phase: IngestPhase) throws {
        if cancellation.isCancelled {
            throw IngestRuntimeError(phase: phase, message: "Ingest cancelled by user")
        }
    }

    public func run() throws -> IngestSessionResult {
        let pairAnalysis = DirectoryPathOverlapValidator.analyze(
            sourcePath: request.sourceURL.path,
            destinationPath: request.destinationURL.path
        )
        guard pairAnalysis.isDisjoint else {
            throw IngestPreflightError.overlappingPaths(
                source: pairAnalysis.sourcePath,
                destination: pairAnalysis.destinationPath,
                relation: pairAnalysis.relation
            )
        }

        let destinationLock: any DestinationIngestLockToken
        switch destinationLockManager.acquire(
            destinationURL: request.destinationURL,
            canonicalPath: pairAnalysis.destinationPath,
            logger: logger
        ) {
        case .acquired(let token):
            destinationLock = token
        case .alreadyLocked:
            throw IngestPreflightError.destinationLocked(destination: pairAnalysis.destinationPath)
        }
        defer { destinationLock.release() }

        let schemeInspection = pathSchemeInspector.inspect(destinationURL: request.destinationURL)
        let schemeDecision = ArchivePathSchemeEvaluator.evaluate(
            resolution: schemeInspection.resolution,
            chosenScheme: request.pathScheme,
            dryRun: request.dryRun,
            allowSchemeChange: request.allowPathSchemeChange
        )

        let pathSchemePreflightNotice: PathSchemePreflightNotice
        switch schemeDecision {
        case .allow:
            pathSchemePreflightNotice = .none
        case .allowWithOverride(let archiveScheme, let chosenScheme):
            pathSchemePreflightNotice = .overridden(archiveScheme: archiveScheme, chosenScheme: chosenScheme)
        case .allowWithUnreadableOverride(let unreadableFiles):
            pathSchemePreflightNotice = .overriddenUnreadableReceipts(unreadableFiles: unreadableFiles)
        case .allowDryRunWithMismatchWarning(
            let archiveScheme,
            let parsedArchiveScheme,
            let chosenScheme,
            let historyContainsMultipleSchemes
        ):
            pathSchemePreflightNotice = .dryRunMismatch(
                archiveScheme: archiveScheme,
                parsedArchiveScheme: parsedArchiveScheme,
                chosenScheme: chosenScheme,
                historyContainsMultipleSchemes: historyContainsMultipleSchemes
            )
        case .allowDryRunWithUnreadableWarning(let unreadableFiles):
            pathSchemePreflightNotice = .dryRunUnreadableReceipts(unreadableFiles: unreadableFiles)
        case .blockMismatch(
            let archiveScheme,
            let parsedArchiveScheme,
            let chosenScheme,
            let historyContainsMultipleSchemes
        ):
            throw IngestPreflightError.pathSchemeMismatch(
                archiveScheme: archiveScheme,
                parsedArchiveScheme: parsedArchiveScheme,
                chosenScheme: chosenScheme,
                historyContainsMultipleSchemes: historyContainsMultipleSchemes
            )
        case .blockUnreadableReceipts(let unreadableFiles):
            throw IngestPreflightError.unreadableReceipts(unreadableFiles: unreadableFiles)
        }

        let detectedMedium = destinationMediumDetector.detectMediumType(at: request.destinationURL)
        let context = IngestSessionContext(
            request: request,
            destinationMediumType: detectedMedium,
            pathSchemePreflightNotice: pathSchemePreflightNotice
        )

        let receiptWriter = try ReceiptWriter(
            destRoot: context.destinationURL,
            sessionID: context.sessionID,
            fileOpenerHooks: destinationFileOpenerHooks,
            injectedDestinationAppendFailureAtEventIndex: faultInjection.receiptFailDestinationAppendAtEventIndex
        )
        receiptWriter.onLineAppended = { [weak self] line in
            self?.emit(.receiptLineAppended(line: line))
        }

        let sleepAssertion = idleSleepAssertionManager.acquire(
            reason: "Fyluro ingest \(context.sessionID)",
            logger: logger
        )
        defer { sleepAssertion?.release() }

        emit(.sessionStarted(
            sessionID: context.sessionID,
            receiptPath: receiptWriter.sink.path,
            receiptSink: receiptWriter.sink.kind.rawValue
        ))

        let cameraLabeler = CameraLabeler.forRun(usingUserCatalog: context.useCameraCatalog)
        let preparationService = IngestPreparationService(
            sourceScanner: SourceScanner(
                forcedMissingCaptureDateRelativePaths: faultInjection.forceMissingCaptureDateRelativePaths,
                cameraLabeler: cameraLabeler
            ),
            cameraLabeler: cameraLabeler,
            destinationPathPlanner: DestinationPathPlanner(pathScheme: request.pathScheme)
        )

        let isoFormatter = ISO8601DateFormatter()
        var state = IngestSessionState()
        state.hardwareVerificationStatus = context.hardwareVerification ? .full : .disabled
        state.touchedPaths.addWrittenReceiptFile(receiptWriter.sink.path)

        try logCommandStartedAndWriteSessionStart(
            context: context,
            logger: logger,
            receiptWriter: receiptWriter
        )

        do {
            try executePipelinePhases(
                context: context,
                state: &state,
                preparationService: preparationService,
                isoFormatter: isoFormatter,
                logger: logger,
                receiptWriter: receiptWriter
            )
        } catch {
            handlePipelineFailure(
                context: context,
                state: &state,
                logger: logger,
                receiptWriter: receiptWriter,
                error: error
            )
        }

        let result = finalizeSession(
            context: context,
            state: &state,
            isoFormatter: isoFormatter,
            logger: logger,
            receiptWriter: receiptWriter
        )

        destinationLock.release()
        emit(.finished(result))
        return result
    }

    static func corruptStagedFileForVerifyMismatch(path: String) throws {
        let fileURL = URL(fileURLWithPath: path, isDirectory: false)
        let handle = try FileHandle(forUpdating: fileURL)
        defer { try? handle.close() }

        try handle.seek(toOffset: 0)
        let originalFirstByte = try handle.read(upToCount: 1) ?? Data([0x00])
        let baseline = originalFirstByte.first ?? 0x00
        let replacement = Data([baseline ^ 0xFF])

        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: replacement)
        try handle.synchronize()
    }
}

public extension IngestSession {
    /// Runs blocking `run()` on a dedicated `Thread` so it does not starve the Swift-concurrency cooperative pool.
    static func begin(
        request: IngestRequest,
        logger: (any IngestLogging)? = nil,
        faultInjection: IngestFaultInjection = .fromEnvironment(),
        previewMetadataCache: (any SourceScanMetadataCaching)? = nil,
        destinationMediumDetector: any DestinationMediumDetecting = IOKitDestinationMediumDetector(),
        pathSchemeInspector: any ArchivePathSchemeInspecting = ArchivePathSchemeInspector()
    ) -> IngestRunHandle {
        let session = IngestSession(
            request: request,
            logger: logger ?? NoopIngestLogger(),
            faultInjection: faultInjection,
            previewMetadataCache: previewMetadataCache,
            destinationMediumDetector: destinationMediumDetector,
            pathSchemeInspector: pathSchemeInspector
        )

        let (stream, continuation) = AsyncStream<IngestEvent>.makeStream(bufferingPolicy: .unbounded)
        session.eventObserver = { event in
            continuation.yield(event)
        }

        let completion = Task<IngestSessionResult, Error>.detached {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<IngestSessionResult, Error>) in
                let thread = Thread {
                    defer { continuation.finish() }
                    do {
                        cont.resume(returning: try session.run())
                    } catch {
                        cont.resume(throwing: error)
                    }
                }
                thread.stackSize = 4 << 20
                thread.name = "fyluro.ingest"
                thread.start()
            }
        }

        return IngestRunHandle(events: stream, completion: completion, session: session)
    }
}
