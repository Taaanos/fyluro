import Foundation
import FyluroCore

extension IngestSession {
    func buildPerFileOutcomes(
        destinationPlan: DestinationPathPlanner.Plan?,
        commitResultsBySourcePath: [String: StagingCommitEngine.FileResult]
    ) -> [PDFReceiptFileOutcome] {
        destinationPlan?.files.map { planned in
            // The commit engine performs its own authoritative, commit-time duplicate
            // check (against whatever now exists at the destination), which can
            // disagree with the plan-time prediction below. Prefer that result when
            // available so PDF output matches totals_by_outcome.
            if let commitResult = commitResultsBySourcePath[planned.candidate.absolutePath] {
                return PDFReceiptFileOutcome(
                    path: commitResult.relativePath,
                    mediaType: planned.candidate.mediaType.rawValue,
                    outcome: commitResult.disposition.rawValue,
                    finalPath: commitResult.finalPath,
                    collisionSuffix: commitResult.disposition == .duplicateNotCopied ? nil : commitResult.collisionSuffix
                )
            }

            return PDFReceiptFileOutcome(
                path: planned.candidate.relativePath,
                mediaType: planned.candidate.mediaType.rawValue,
                outcome: planned.disposition.rawValue,
                finalPath: planned.finalPath,
                collisionSuffix: planned.collisionSuffix
            )
        } ?? []
    }

    func buildSummaryData(
        finalStatus: String,
        dryRun: Bool,
        commitStageCompleted: Bool,
        scanSummary: ScanSummary?,
        destinationPlan: DestinationPathPlanner.Plan?,
        destinationRootPath: String,
        cardAssessment: CameraCardAssessment?,
        outcomeTotals: ReceiptOutcomeTotals,
        bytesCheckedExisting: Int64 = 0,
        libraryFileHashChangedWarnings: [LibraryFileHashChangedWarning] = [],
        touchedPaths: ReceiptTouchedPaths,
        receiptWriter: ReceiptWriter,
        pdfSummaryPath: String?,
        phaseTimings: PhaseTimingTracker,
        isoFormatter: ISO8601DateFormatter,
        pathSchemeString: String,
        pathSchemePreflightNotice: PathSchemePreflightNotice = .none,
        filmModeOverride: FilmModeOverride? = nil,
        filmModeExifApplied: Int = 0,
        filmModeExifSkipped: Int = 0,
        hardwareVerificationStatus: HardwareVerificationStatus = .full
    ) -> [String: Any] {
        let candidates = scanSummary?.candidates ?? []
        let dateRange = buildDateRange(candidates: candidates, formatter: isoFormatter)
        let phaseTimingsPayload = phaseTimings.allPhases().map { timing in
            [
                "phase": timing.phase.rawValue,
                "milliseconds": timing.milliseconds,
            ] as [String: Any]
        }
        let bytesProcessed = (scanSummary?.photoBytes ?? 0) + (scanSummary?.videoBytes ?? 0) + (scanSummary?.audioBytes ?? 0)
        let plannedFileCount = destinationPlan?.files.count ?? 0

        let cameraLabels = cardAssessment?.distribution.map { entry in
            [
                "label": entry.cameraLabel,
                "file_count": entry.fileCount,
            ] as [String: Any]
        } ?? []

        var summary: [String: Any] = [
            "status": finalStatus,
            "verified_ok": commitStageCompleted && outcomeTotals.copied == outcomeTotals.verified,
            "dry_run": dryRun,
            "totals_by_media_type": [
                "photos": scanSummary?.photoCount ?? 0,
                "videos": scanSummary?.videoCount ?? 0,
                "audio": scanSummary?.audioCount ?? 0,
            ],
            "totals_by_outcome": [
                "copied": outcomeTotals.copied,
                "verified": outcomeTotals.verified,
                "committed": outcomeTotals.committed,
                "duplicate_not_copied": outcomeTotals.duplicateNotCopied,
                "conflicts_renamed": outcomeTotals.conflictsRenamed,
                "errors": outcomeTotals.errors,
                "planned_stage_and_commit": outcomeTotals.plannedStageAndCommit,
            ],
            "bytes_processed": bytesProcessed,
            "bytes_checked_existing": bytesCheckedExisting,
            "path_scheme": pathSchemeString,
            "date_range": dateRange,
            "known_camera_file_count": cardAssessment?.knownCameraFileCount ?? 0,
            "unknown_camera_file_count": cardAssessment?.unknownCameraFileCount ?? 0,
            "camera_labels": cameraLabels,
            "phase_timings_ms": phaseTimingsPayload,
            "receipt_paths": receiptWriter.receiptPaths.map { ["kind": $0.kind.rawValue, "path": $0.path] },
            "receipt_sink_transitions": receiptWriter.sinkTransitions.map(\.payload),
            "touched_paths": touchedPaths.payload(with: receiptWriter),
            "planned_file_count": plannedFileCount,
            "pdf_summary_path": pdfSummaryPath ?? "not_written",
            "film_mode": FilmModeOverride.receiptPayload(
                for: filmModeOverride,
                exifAppliedCount: filmModeExifApplied,
                exifSkippedCount: filmModeExifSkipped
            ),
        ]
        for (key, value) in LibraryFileHashChangedWarning.summaryReceiptFields(
            for: libraryFileHashChangedWarnings,
            destinationRoot: destinationRootPath
        ) {
            summary[key] = value
        }
        for (key, value) in pathSchemePreflightNotice.receiptPayload {
            summary[key] = value
        }
        for (key, value) in hardwareVerificationStatus.receiptPayload {
            summary[key] = value
        }
        return summary
    }

    func buildDateRange(candidates: [MediaCandidate], formatter: ISO8601DateFormatter) -> [String: Any] {
        guard let range = MediaCandidate.summaryDateRange(for: candidates) else {
            return ["start": "unknown", "end": "unknown"]
        }

        return [
            "start": formatter.string(from: range.start),
            "end": formatter.string(from: range.end),
        ]
    }
}
