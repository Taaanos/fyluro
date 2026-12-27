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
        let session = IngestSession(
            request: request,
            logger: logger,
            eventObserver: dryRunProgressReporter.map { reporter in
                { event in
                    reporter.handle(event)
                }
            }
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

        let exitCode = FyluroExitCode.resolve(
            finalStatus: result.finalStatus,
            failurePhase: result.failurePhase
        )

        let finalSummaryRenderer = FinalSummaryRenderer()
        if json {
            print(finalSummaryRenderer.renderJSON(result, exitCode: exitCode.rawValue))
        } else {
            print(finalSummaryRenderer.renderHuman(result, exitCode: exitCode.rawValue))
        }

        if exitCode != .success {
            throw ExitCode(exitCode.rawValue)
        }
    }

    private func warnIfPathSchemePreflightNoticed(_ notice: PathSchemePreflightNotice) {
        switch notice {
        case .none, .overridden, .overriddenUnreadableReceipts:
            return
        case .dryRunMismatch(
            let archiveScheme,
            let parsedArchiveScheme,
            let chosenScheme,
            let historyContainsMultipleSchemes
        ):
            let archiveLabel = parsedArchiveScheme?.displayLabel ?? archiveScheme
            let chosenLabel = ImportPathScheme.parseReceiptPathSchemeString(chosenScheme)?.displayLabel ?? chosenScheme
            var lines: [String] = [
                "warning: destination path scheme mismatch (dry run continued).",
                "  archive scheme: \(TerminalTextSanitizer.sanitize(archiveLabel))",
                "  chosen scheme: \(TerminalTextSanitizer.sanitize(chosenLabel))",
            ]
            if historyContainsMultipleSchemes {
                lines.append("  note: earlier archive receipts also contain another scheme.")
            }
            if let parsedArchiveScheme {
                if let matchingFlags = parsedArchiveScheme.cliMatchingArguments {
                    if matchingFlags.isEmpty {
                        lines.append("  to match the archive, use the default path scheme flags.")
                    } else {
                        lines.append("  to match the archive, pass: \(matchingFlags.joined(separator: " "))")
                    }
                    lines.append("  for a real run, match the archive scheme or pass --allow-path-scheme-change.")
                } else {
                    lines.append("  note: this archive uses an app-only custom folder scheme. Use Fyluro.app to match it, or pass --allow-path-scheme-change for a real run.")
                }
            } else {
                lines.append("  for a real run, match the archive scheme or pass --allow-path-scheme-change.")
            }
            FileHandle.standardError.write(Data((lines.joined(separator: "\n") + "\n").utf8))
        case .dryRunUnreadableReceipts(let unreadableFiles):
            let preview = unreadableFiles.prefix(5).map(TerminalTextSanitizer.sanitize).joined(separator: ", ")
            let suffix = unreadableFiles.count > 5 ? " (and \(unreadableFiles.count - 5) more)" : ""
            let message = "warning: cannot verify archive path scheme because _ingest_receipts/ contains unreadable receipt files: \(preview)\(suffix) (dry run continued; a real run requires --allow-path-scheme-change).\n"
            FileHandle.standardError.write(Data(message.utf8))
        }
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
