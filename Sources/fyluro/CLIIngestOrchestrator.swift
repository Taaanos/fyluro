import ArgumentParser
import Foundation
import FyluroCore
import FyluroEngine
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

extension FyluroCLI {
    mutating func run() throws {
        let pathScheme = try resolvePathScheme()
        let logger = StructuredLogger(verbose: verbose)
        warnIfCameraCatalogIsUnreadable()

        let resolvedPaths = try VolumeResolver(
            explicitSourcePath: source,
            explicitDestinationPath: dest,
            detectTimeoutSeconds: detectTimeoutSeconds,
            forceSourcePicker: pickSource,
            forceDestinationPicker: pickDest,
            logger: logger
        ).resolve()

        let request = IngestRequest(
            sourceURL: resolvedPaths.sourceURL,
            destinationURL: resolvedPaths.destinationURL,
            sourceResolution: resolvedPaths.sourceResolution,
            destinationResolution: resolvedPaths.destinationResolution,
            pathScheme: pathScheme,
            dryRun: dryRun,
            writePDF: pdf,
            maxParallelCopies: maxParallelCopies,
            jsonSummaryRequested: json,
            detectTimeoutSeconds: detectTimeoutSeconds,
            pickSource: pickSource,
            pickDestination: pickDest,
            allowPathSchemeChange: allowPathSchemeChange
        )

        let dryRunProgressReporter = dryRun ? CLIDryRunProgressReporter() : nil
        let eventObserver: (@Sendable (IngestEvent) -> Void)?
        if let dryRunProgressReporter {
            eventObserver = { event in
                dryRunProgressReporter.handle(event)
            }
        } else {
            eventObserver = nil
        }
        let session = IngestSession(
            request: request,
            logger: logger,
            eventObserver: eventObserver
        )
        let signalCoordinator = CLISignalCoordinator(
            onFirstSignal: { sig in
                let name = CLISignalCoordinator.signalName(sig)
                let message = "Received \(name); cancelling ingest at next safe boundary...\n"
                FileHandle.standardError.write(Data(message.utf8))
                session.cancel()
            },
            onSecondSignal: { sig in
                let name = CLISignalCoordinator.signalName(sig)
                let message = "Received second signal (\(name)); exiting immediately.\n"
                FileHandle.standardError.write(Data(message.utf8))
                _exit(128 + sig)
            }
        )
        let signalMonitor = CLISignalMonitor()
        signalMonitor.start { sig in
            signalCoordinator.handleSignal(sig)
        }
        defer {
            signalMonitor.stop()
        }

        let result: IngestSessionResult
        do {
            result = try session.run()
        } catch let preflightError as IngestPreflightError {
            let sanitized = preflightError.localizedDescription
                .split(separator: "\n", omittingEmptySubsequences: false)
                .map { TerminalTextSanitizer.sanitize(String($0)) }
                .joined(separator: "\n")
            FileHandle.standardError.write(Data("Error: \(sanitized)\n".utf8))
            throw ExitCode(FyluroExitCode.failure.rawValue)
        }

        warnIfPathSchemePreflightNoticed(result.pathSchemePreflightNotice)
        warnIfLibraryFilesChanged(result.libraryFileHashChangedWarnings)

        let ejectReport: CLIEjectReport?
        if eject {
            let report = CLISourceEjectCoordinator.run(
                result: result,
                sourceURL: resolvedPaths.sourceURL,
                destinationURL: resolvedPaths.destinationURL
            )
            warnIfEjectFailedOrSkipped(report)
            ejectReport = report
        } else {
            ejectReport = nil
        }

        let exitCode = FyluroExitCode.resolve(
            finalStatus: result.finalStatus,
            failurePhase: result.failurePhase
        )

        let finalSummaryRenderer = FinalSummaryRenderer()
        if json {
            print(finalSummaryRenderer.renderJSON(result, exitCode: exitCode.rawValue, ejectReport: ejectReport))
        } else {
            print(finalSummaryRenderer.renderHuman(result, exitCode: exitCode.rawValue, ejectReport: ejectReport))
        }

        if exitCode != .success {
            throw ExitCode(exitCode.rawValue)
        }
    }

    private func warnIfEjectFailedOrSkipped(_ report: CLIEjectReport) {
        switch report {
        case .ejected:
            return
        case let .failed(_, volumeName, reason):
            let safeName = TerminalTextSanitizer.sanitize(volumeName)
            let safeReason = TerminalTextSanitizer.sanitize(reason)
            FileHandle.standardError.write(Data("warning: could not eject \(safeName): \(safeReason) Volume left mounted.\n".utf8))
        case let .skipped(reason):
            let safeReason = TerminalTextSanitizer.sanitize(reason.humanDescription)
            FileHandle.standardError.write(Data("warning: skipped eject: \(safeReason).\n".utf8))
        }
    }

    private func warnIfPathSchemePreflightNoticed(_ notice: PathSchemePreflightNotice) {
        guard let warning = PathSchemePreflightMessageFormatter.dryRunWarning(
            for: notice,
            sanitize: TerminalTextSanitizer.sanitize
        ) else {
            return
        }
        FileHandle.standardError.write(Data((warning + "\n").utf8))
    }

    private func warnIfLibraryFilesChanged(_ warnings: [LibraryFileHashChangedWarning]) {
        guard !warnings.isEmpty else {
            return
        }

        var lines: [String] = []
        for warning in warnings.prefix(10) {
            let safePath = TerminalTextSanitizer.sanitize(warning.finalPath)
            let safeSession = TerminalTextSanitizer.sanitize(warning.receiptSessionID)
            lines.append("warning: existing library file hash changed since prior receipt \(safeSession): \(safePath)")
        }
        if warnings.count > 10 {
            lines.append("warning: and \(warnings.count - 10) more existing library file(s) changed since prior receipts.")
        }
        FileHandle.standardError.write(Data((lines.joined(separator: "\n") + "\n").utf8))
    }

    private func warnIfCameraCatalogIsUnreadable() {
        let reader = CameraUserCatalogReader()
        guard case .malformed(let reason) = reader.load() else {
            return
        }

        let safePath = TerminalTextSanitizer.sanitize(reader.fileURL.path)
        let safeReason = TerminalTextSanitizer.sanitize(reason)
        let message = "warning: camera catalog \(safePath) is unreadable (\(safeReason)); cameras will use their raw model code as the label.\n"
        FileHandle.standardError.write(Data(message.utf8))
    }

    private func resolvePathScheme() throws -> ImportPathScheme {
        let chronologicalLayout: PathChronologicalLayout
        if let pathChronological {
            guard let parsed = PathChronologicalLayout.parseCLIValue(pathChronological) else {
                throw ValidationError("--path-chronological must be one of: YYYY/YYYYMM, YYYY/MM, YYYY")
            }
            chronologicalLayout = parsed
        } else {
            chronologicalLayout = .yearYearMonthCompact
        }

        return ImportPathScheme(
            chronologicalLayout: chronologicalLayout,
            includeCameraFolder: !pathNoCamera,
            splitPhotoCompression: pathSplitRaw
        )
    }
}

enum CLIEjectReport: Equatable, Sendable {
    case ejected(volumePath: String, volumeName: String)
    case failed(volumePath: String, volumeName: String, reason: String)
    case skipped(reason: SourceEjectIneligibleReason)
}

enum CLISourceEjectCoordinator {
    static func run(
        result: IngestSessionResult,
        sourceURL: URL,
        destinationURL: URL,
        volumeEjector: any VolumeEjecting = SystemVolumeEjector()
    ) -> CLIEjectReport {
        let sourceVolume = volumeEjector.inspectVolume(for: sourceURL)
        let destinationVolume = volumeEjector.inspectVolume(for: destinationURL)
        let eligibility = SourceEjectEligibilityEvaluator.evaluate(
            SourceEjectEvaluationInput(
                finalStatus: result.finalStatus,
                dryRun: result.dryRun,
                candidateCount: result.counts.candidates,
                verifiedItemCount: result.counts.committed + result.counts.duplicateNotCopied,
                errorCount: result.counts.errors,
                sourceVolume: sourceVolume,
                destinationVolume: destinationVolume
            )
        )

        switch eligibility {
        case let .eligible(volumePath, volumeName):
            let outcome = volumeEjector.ejectVolume(at: URL(fileURLWithPath: volumePath, isDirectory: true))
            switch outcome {
            case .ejected:
                return .ejected(volumePath: volumePath, volumeName: volumeName)
            case .failed(let reason):
                return .failed(volumePath: volumePath, volumeName: volumeName, reason: reason)
            }
        case .ineligible(let reason):
            return .skipped(reason: reason)
        }
    }
}

// Guarded by NSLock so progress emitted from ingest threads writes serialized lines to stderr.
private final class CLIDryRunProgressReporter: @unchecked Sendable {
    private let lock = NSLock()
    private let minInterval: TimeInterval = 0.5
    private var lastEmitAt = Date.distantPast
    private var emittedFinal = false

    func handle(_ event: IngestEvent) {
        guard case let .planProgress(filesChecked, totalFiles, duplicatesFound, bytesCheckedExisting, currentPath) = event else {
            return
        }

        lock.lock()
        let now = Date()
        let isFinal = totalFiles > 0 && filesChecked >= totalFiles
        if isFinal {
            if emittedFinal {
                lock.unlock()
                return
            }
            emittedFinal = true
        } else if now.timeIntervalSince(lastEmitAt) < minInterval {
            lock.unlock()
            return
        }
        lastEmitAt = now
        lock.unlock()

        let formattedBytes = ByteCountFormatter.string(fromByteCount: bytesCheckedExisting, countStyle: .file)
        let suffix: String
        if let currentPath, !currentPath.isEmpty {
            suffix = " (\(TerminalTextSanitizer.sanitize(currentPath)))"
        } else {
            suffix = ""
        }
        let line = "[dry-run] checking existing files: \(filesChecked)/\(totalFiles), already in library (hash-verified): \(duplicatesFound), checked: \(formattedBytes)\(suffix)\n"
        FileHandle.standardError.write(Data(line.utf8))
    }
}
