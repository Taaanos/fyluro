import Foundation
import FyluroCore

extension IngestSession {
    func handlePipelineFailure(
        context: IngestSessionContext,
        state: inout IngestSessionState,
        logger: any IngestLogging,
        receiptWriter: ReceiptWriter,
        error: Error
    ) {
        let failureContext = IngestFailureContextResolver.resolve(error)
        state.outcome = .aborted(phase: failureContext.phase, reason: failureContext.message)
        emit(.errorRecorded(phase: failureContext.phase, message: failureContext.message, paths: []))
        state.outcomeTotals.errors += 1
        state.rememberError("[\(failureContext.phase.rawValue)] \(failureContext.message)")

        state.phaseTimings.finishActiveOnFailure(for: failureContext.phase)

        let skipGenericReceiptError = (error as? IngestRuntimeError)?.receiptErrorRecorded ?? false

        logger.error("session_aborted", metadata: [
            "session_id": context.sessionID,
            "phase": failureContext.phase.rawValue,
            "error": failureContext.message,
        ])

        if !skipGenericReceiptError {
            do {
                try receiptWriter.append(eventType: .error, phase: failureContext.phase, data: [
                    "error": failureContext.message,
                ])
            } catch {
                logger.error("receipt_append_failed_after_abort", metadata: [
                    "session_id": context.sessionID,
                    "error": error.localizedDescription,
                ])
            }
        }
    }

    func finalizeSession(
        context: IngestSessionContext,
        state: inout IngestSessionState,
        isoFormatter: ISO8601DateFormatter,
        logger: any IngestLogging,
        receiptWriter: ReceiptWriter
    ) -> IngestSessionResult {
        emit(.phaseChanged(.finalize))
        if state.outcome.isCompleted, !context.dryRun {
            do {
                if try StagingSessionCleanup(
                    destinationRoot: context.destinationURL,
                    fileOpenerHooks: destinationFileOpenerHooks
                ).removeIfPresent(path: context.stagingSessionPath) {
                    state.touchedPaths.addDeletedPath(context.relativeToDestination(context.stagingSessionPath))
                    logger.info("staging_session_removed", metadata: [
                        "session_id": context.sessionID,
                        "path": context.stagingSessionPath,
                    ])
                }
            } catch {
                state.outcomeTotals.errors += 1
                let message = "Failed to remove staging session directory: \(error.localizedDescription)"
                state.rememberError("[finalize] \(message)")
                emit(.errorRecorded(phase: .finalize, message: message, paths: [context.stagingSessionPath]))
                logger.warn("staging_session_remove_failed", metadata: [
                    "session_id": context.sessionID,
                    "path": context.stagingSessionPath,
                    "error": error.localizedDescription,
                ])
                do {
                    try receiptWriter.append(eventType: .error, phase: .finalize, data: [
                        "error": message,
                        "staging_path": context.relativeToDestination(context.stagingSessionPath),
                    ])
                } catch {
                    logger.error("receipt_append_failed_after_cleanup_error", metadata: [
                        "session_id": context.sessionID,
                        "error": error.localizedDescription,
                    ])
                }
            }
        }

        let finalizePhaseStartedAt = Date()

        func makeSummaryData(from currentState: IngestSessionState) -> [String: Any] {
            buildSummaryData(
                finalStatus: currentState.outcome.statusString,
                dryRun: context.dryRun,
                commitStageCompleted: currentState.commitStageCompleted,
                scanSummary: currentState.scanSummary,
                destinationPlan: currentState.destinationPlan,
                destinationRootPath: context.destinationURL.path,
                cardAssessment: currentState.cardAssessment,
                outcomeTotals: currentState.outcomeTotals,
                bytesCheckedExisting: currentState.bytesCheckedExisting,
                libraryFileHashChangedWarnings: currentState.libraryFileHashChangedWarnings,
                touchedPaths: currentState.touchedPaths,
                receiptWriter: receiptWriter,
                pdfSummaryPath: currentState.pdfSummaryPath,
                phaseTimings: currentState.phaseTimings,
                isoFormatter: isoFormatter,
                pathSchemeString: context.pathSchemeString,
                pathSchemePreflightNotice: context.pathSchemePreflightNotice,
                filmModeOverride: context.filmModeOverride,
                filmModeExifApplied: currentState.filmModeExifApplied,
                filmModeExifSkipped: currentState.filmModeExifSkipped,
                hardwareVerificationStatus: currentState.hardwareVerificationStatus
            )
        }

        var summaryData = makeSummaryData(from: state)

        if context.pdf {
            do {
                let effectiveScanSummary = state.scanSummary ?? ScanSummary(
                    candidates: [],
                    photoCount: 0,
                    videoCount: 0,
                    audioCount: 0,
                    photoBytes: 0,
                    videoBytes: 0,
                    audioBytes: 0,
                    filesInTypicalLocations: 0,
                    filesOutsideTypicalLocations: 0,
                    errors: []
                )

                let perFileOutcomes = buildPerFileOutcomes(
                    destinationPlan: state.destinationPlan,
                    commitResultsBySourcePath: state.commitResultsBySourcePath
                )

                let pdfURL = try PDFReceiptExporter(
                    destinationRoot: context.destinationURL,
                    fallbackRoot: receiptWriter.fallbackRoot,
                    fileOpenerHooks: destinationFileOpenerHooks
                ).write(
                    sessionID: context.sessionID,
                    sourcePath: context.sourceURL.path,
                    destinationPath: context.destinationURL.path,
                    dryRun: context.dryRun,
                    receiptSink: receiptWriter.sink,
                    generatedAt: Date(),
                    finalStatus: state.outcome.statusString,
                    failurePhase: state.outcome.failurePhase,
                    failureReason: state.outcome.failureReason,
                    summary: summaryData,
                    scanSummary: effectiveScanSummary,
                    perFileOutcomes: perFileOutcomes
                )

                state.pdfSummaryPath = pdfURL.path
                state.touchedPaths.addWrittenReceiptFile(pdfURL.path)

                logger.info("receipt_pdf_written", metadata: [
                    "session_id": context.sessionID,
                    "path": pdfURL.path,
                ])

                try receiptWriter.append(eventType: .receiptPDFWritten, phase: .finalize, data: [
                    "path": pdfURL.path,
                ], flushPolicy: .deferred)
            } catch {
                state.outcomeTotals.errors += 1
                let message = "PDF receipt write failed: \(error.localizedDescription)"
                let expectedPDFPath = URL(fileURLWithPath: receiptWriter.sink.path, isDirectory: false)
                    .deletingPathExtension()
                    .appendingPathExtension("summary.pdf")
                    .path
                state.rememberError("[finalize] \(message)")
                emit(.errorRecorded(phase: .finalize, message: message, paths: [expectedPDFPath]))
                logger.warn("receipt_pdf_write_failed", metadata: [
                    "session_id": context.sessionID,
                    "error": message,
                ])
                do {
                    try receiptWriter.append(eventType: .error, phase: .finalize, data: [
                        "error": message,
                    ])
                } catch {
                    logger.error("receipt_append_failed_after_pdf_error", metadata: [
                        "session_id": context.sessionID,
                        "error": error.localizedDescription,
                    ])
                }
            }

            summaryData = makeSummaryData(from: state)
        }

        var summaryEventWritten = false
        do {
            try receiptWriter.append(eventType: .summary, phase: .finalize, data: summaryData, flushPolicy: .deferred)
            summaryEventWritten = true
        } catch {
            logger.error("receipt_summary_write_failed", metadata: [
                "session_id": context.sessionID,
                "error": error.localizedDescription,
            ])
        }

        var finishedData: [String: Any] = [
            "status": state.outcome.statusString,
            "dry_run": context.dryRun,
            "candidate_count": state.scanSummary?.candidates.count ?? 0,
            "error_count": state.outcomeTotals.errors,
            "receipt_path": receiptWriter.sink.path,
            "receipt_sink": receiptWriter.sink.kind.rawValue,
            "summary_event_written": summaryEventWritten,
            "path_scheme": context.pathSchemeString,
        ]

        if case let .aborted(failurePhase, failureReason) = state.outcome {
            finishedData["failure_phase"] = failurePhase.rawValue
            finishedData["error"] = failureReason
        }

        do {
            try receiptWriter.append(eventType: .sessionFinished, phase: .finalize, data: finishedData, flushPolicy: .fullSync)
        } catch {
            try? receiptWriter.flush(fullSync: true)
            logger.error("receipt_session_finished_write_failed", metadata: [
                "session_id": context.sessionID,
                "error": error.localizedDescription,
            ])
        }
        state.phaseTimings.capture(.finalize, startedAt: finalizePhaseStartedAt)

        let counts = IngestCounts(
            candidates: state.scanSummary?.candidates.count ?? 0,
            photos: state.scanSummary?.photoCount ?? 0,
            videos: state.scanSummary?.videoCount ?? 0,
            audios: state.scanSummary?.audioCount ?? 0,
            sidecars: state.scanSummary?.sidecarCount ?? 0,
            copied: state.outcomeTotals.copied,
            verified: state.outcomeTotals.verified,
            committed: state.outcomeTotals.committed,
            duplicateNotCopied: state.outcomeTotals.duplicateNotCopied,
            conflictsRenamed: state.outcomeTotals.conflictsRenamed,
            errors: state.outcomeTotals.errors
        )

        return IngestSessionResult(
            sessionID: context.sessionID,
            finalStatus: state.outcome.statusString,
            dryRun: context.dryRun,
            receiptPath: receiptWriter.sink.path,
            receiptSink: receiptWriter.sink.kind.rawValue,
            stagingSessionPath: context.stagingSessionPath,
            pdfSummaryPath: state.pdfSummaryPath,
            failurePhase: state.outcome.failurePhase,
            failureReason: state.outcome.failureReason,
            firstErrors: state.firstErrors,
            phaseTimings: state.phaseTimings.allPhases(),
            counts: counts,
            idempotency: IngestIdempotency(finalStatus: state.outcome.statusString, dryRun: context.dryRun, counts: counts),
            filmModeExifApplied: state.filmModeExifApplied,
            filmModeExifSkipped: state.filmModeExifSkipped,
            pathSchemePreflightNotice: context.pathSchemePreflightNotice,
            bytesCheckedExisting: state.bytesCheckedExisting,
            libraryFileHashChangedWarnings: state.libraryFileHashChangedWarnings,
            hardwareVerificationStatus: state.hardwareVerificationStatus
        )
    }
}
