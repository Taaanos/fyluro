import Foundation
import FyluroCore

extension IngestSession {
    func buildSummaryData(
        finalStatus: String,
        dryRun: Bool,
        commitStageCompleted: Bool,
        scanSummary: ScanSummary?,
        destinationPlan: DestinationPathPlanner.Plan?,
        cardAssessment: CameraCardAssessment?,
        outcomeTotals: ReceiptOutcomeTotals,
        bytesCheckedExisting: Int64 = 0,
        libraryFileHashChangedWarnings: [LibraryFileHashChangedWarning] = [],
        touchedPaths: ReceiptTouchedPaths,
        commitResultsBySourcePath: [String: StagingCommitEngine.FileResult] = [:],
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
        let candidateFileCount = scanSummary?.candidates.count ?? 0
        let plannedFileCount = destinationPlan?.files.count ?? 0
        let totalDurationMs = phaseTimingsPayload.reduce(0) { partial, payload in
            partial + ((payload["milliseconds"] as? Int) ?? 0)
        }

        let cameraLabels = cardAssessment?.distribution.map { entry in
            [
                "label": entry.cameraLabel,
                "file_count": entry.fileCount,
            ] as [String: Any]
        } ?? []

        let perFileOutcomes = destinationPlan?.files.map { planned -> [String: Any] in
            // The commit engine performs its own authoritative, commit-time duplicate
            // check (against whatever now exists at the destination), which can
            // disagree with the plan-time prediction below. Prefer that result when
            // available so per_file_outcomes matches totals_by_outcome.
            if let commitResult = commitResultsBySourcePath[planned.candidate.absolutePath] {
                var payload: [String: Any] = [
                    "path": commitResult.relativePath,
                    "source_path": commitResult.sourcePath,
                    "media_type": planned.candidate.mediaType.rawValue,
                    "outcome": commitResult.disposition.rawValue,
                    "final_path": commitResult.finalPath,
                    "executed": true,
                ]
                payload["staging_path"] = commitResult.stagingPath
                if commitResult.disposition == .duplicateNotCopied {
                    payload["duplicate_of_path"] = commitResult.finalPath
                } else if let collisionSuffix = commitResult.collisionSuffix {
                    payload["collision_suffix"] = collisionSuffix
                }
                return payload
            }

            let executed: Bool
            if dryRun {
                executed = false
            } else if planned.disposition == .duplicateNotCopied {
                executed = false
            } else if let stagingPath = planned.stagingPath {
                executed = touchedPaths.hasWrittenStagingFile(stagingPath) || touchedPaths.hasMoveFromStaging(stagingPath)
            } else {
                executed = false
            }

            var payload: [String: Any] = [
                "path": planned.candidate.relativePath,
                "source_path": planned.candidate.absolutePath,
                "media_type": planned.candidate.mediaType.rawValue,
                "outcome": planned.disposition.rawValue,
                "final_path": planned.finalPath,
                "executed": executed,
            ]

            if let stagingPath = planned.stagingPath {
                payload["staging_path"] = stagingPath
            }
            if let duplicateOfPath = planned.duplicateOfPath {
                payload["duplicate_of_path"] = duplicateOfPath
            }
            if let collisionSuffix = planned.collisionSuffix {
                payload["collision_suffix"] = collisionSuffix
            }

            return payload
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
            "analysis": [
                "total_duration_ms": totalDurationMs,
                "total_size_bytes": bytesProcessed,
                "candidate_file_count": candidateFileCount,
                "planned_file_count": plannedFileCount,
                "phase_timings_ms": phaseTimingsPayload,
            ],
            "per_file_outcomes": perFileOutcomes,
            "pdf_summary_path": pdfSummaryPath ?? "not_written",
            "resume_hook": receiptWriter.resumeHook(),
            "film_mode": filmModeSummaryPayload(
                override: filmModeOverride,
                applied: filmModeExifApplied,
                skipped: filmModeExifSkipped
            ),
        ]
        if !libraryFileHashChangedWarnings.isEmpty {
            summary["library_file_hash_changed_count"] = libraryFileHashChangedWarnings.count
            summary["library_file_hash_changed"] = libraryFileHashChangedWarnings.prefix(200).map { warning -> [String: Any] in
                [
                    "path": warning.relativeSourcePath,
                    "source_path": warning.sourcePath,
                    "final_path": warning.finalPath,
                    "bytes": warning.bytes,
                    "hash_sha256_receipt": warning.receiptHashSHA256,
                    "hash_sha256_disk": warning.diskHashSHA256,
                    "receipt_session_id": warning.receiptSessionID,
                    "message": warning.message,
                ]
            }
        }
        for (key, value) in pathSchemePreflightNotice.receiptPayload {
            summary[key] = value
        }
        for (key, value) in hardwareVerificationStatus.receiptPayload {
            summary[key] = value
        }
        return summary
    }

    private func filmModeSummaryPayload(
        override: FilmModeOverride?,
        applied: Int,
        skipped: Int
    ) -> [String: Any] {
        guard let override else {
            return ["used": false]
        }
        var payload: [String: Any] = [
            "used": true,
            "year": override.year,
            "month": override.month,
            "camera": override.camera,
            "exif_applied_count": applied,
            "exif_skipped_count": skipped,
        ]
        if let filmStock = override.filmStock {
            payload["film_stock"] = filmStock
        }
        if let iso = override.iso {
            payload["iso"] = iso
        }
        if let lens = override.lens {
            payload["lens"] = lens
        }
        if let shotAtISO = override.shotAtISO {
            payload["shot_at_iso"] = shotAtISO
        }
        if let developmentNotes = override.developmentNotes {
            payload["development_notes"] = developmentNotes
        }
        if let scannerSetup = override.scannerSetup {
            payload["scanner"] = scannerSetup
        }
        if let creator = override.creator {
            payload["creator"] = creator
        }
        if let copyright = override.copyright {
            payload["copyright"] = copyright
        }
        return payload
    }
    func buildDateRange(candidates: [MediaCandidate], formatter: ISO8601DateFormatter) -> [String: Any] {
        guard !candidates.isEmpty else {
            return ["start": "unknown", "end": "unknown"]
        }

        let dates = candidates.map(captureDateForSummary(_:))
        guard let start = dates.min(), let end = dates.max() else {
            return ["start": "unknown", "end": "unknown"]
        }

        return [
            "start": formatter.string(from: start),
            "end": formatter.string(from: end),
        ]
    }
    func captureDateForSummary(_ candidate: MediaCandidate) -> Date {
        if let photoDate = candidate.photoMetadata?.captureDateTime {
            return photoDate
        }

        if let videoDate = candidate.videoMetadata?.captureDateTime {
            return videoDate
        }

        if let audioDate = candidate.audioMetadata?.captureDateTime {
            return audioDate
        }

        return candidate.mtime
    }
}
