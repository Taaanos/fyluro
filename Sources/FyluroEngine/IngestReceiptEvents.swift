import Foundation

extension IngestSession {
    func recordCopyResults(
        _ results: [StagingCopyEngine.FileResult],
        outcomeTotals: inout ReceiptOutcomeTotals
    ) {
        for result in results {
            outcomeTotals.copied += 1
            if !result.verificationSkipped && result.verifiedHashSHA256 != nil {
                outcomeTotals.verified += 1
            }
        }
    }

    func appendCopyFailure(
        _ failure: StagingCopyEngine.FileFailure,
        context: IngestSessionContext,
        receiptWriter: ReceiptWriter,
        outcomeTotals: inout ReceiptOutcomeTotals
    ) throws {
        var errorData: [String: Any] = [
            "path": failure.relativePath,
            "staging_path": context.relativeToDestination(failure.stagingPath),
            "final_path": context.relativeToDestination(failure.finalPath),
            "error": failure.message,
        ]
        if let expectedBytes = failure.expectedBytes {
            errorData["expected_bytes"] = expectedBytes
        }
        if let actualBytes = failure.actualBytes {
            errorData["bytes"] = actualBytes
        }

        switch failure.phase {
        case .verify:
            outcomeTotals.copied += 1
            if let expectedHash = failure.expectedHashSHA256 {
                errorData["hash_sha256_source"] = expectedHash
            }
            if let actualHash = failure.actualHashSHA256 {
                errorData["hash_sha256_staging"] = actualHash
                errorData["hash_match"] = failure.expectedHashSHA256 == actualHash
            }
        case .copy:
            if let expectedHash = failure.expectedHashSHA256 {
                errorData["hash_sha256"] = expectedHash
            }
        case .scan, .plan, .commit, .finalize:
            break
        }

        try receiptWriter.append(eventType: .error, phase: failure.phase, data: errorData)
    }

    func appendCommitResults(
        _ results: [StagingCommitEngine.FileResult],
        context: IngestSessionContext,
        receiptWriter: ReceiptWriter,
        outcomeTotals: inout ReceiptOutcomeTotals
    ) throws {
        for result in results {
            let relativeFinalPath = context.relativeToDestination(result.finalPath)
            switch result.disposition {
            case .committed:
                outcomeTotals.committed += 1

                if result.collisionResolved {
                    outcomeTotals.conflictsRenamed += 1
                    try receiptWriter.append(eventType: .conflictRenamed, phase: .commit, data: [
                        "path": result.relativePath,
                        "final_path": relativeFinalPath,
                        "collision_suffix": result.collisionSuffix ?? 0,
                    ], flushPolicy: .deferred)
                }

                var data: [String: Any] = [
                    "path": result.relativePath,
                    "final_path": relativeFinalPath,
                    "bytes": result.bytesCopied,
                    "hash_sha256": result.sourceHashSHA256,
                    "verified": true,
                ]
                if let collisionSuffix = result.collisionSuffix {
                    data["collision_suffix"] = collisionSuffix
                }
                if result.moveStrategy != .rename {
                    data["move_strategy"] = result.moveStrategy.rawValue
                }
                try receiptWriter.append(eventType: .fileCommitted, phase: .commit, data: data, flushPolicy: .deferred)

            case .duplicateNotCopied:
                outcomeTotals.duplicateNotCopied += 1

                var duplicateData: [String: Any] = [
                    "path": result.relativePath,
                    "duplicate_of_path": relativeFinalPath,
                    "hash_sha256": result.sourceHashSHA256,
                ]
                if let collisionSuffix = result.collisionSuffix {
                    duplicateData["collision_suffix"] = collisionSuffix
                }
                try receiptWriter.append(eventType: .duplicateSkipped, phase: .commit, data: duplicateData, flushPolicy: .deferred)
            }
        }
        try receiptWriter.flush()
    }

    func appendCommitFailure(
        _ failure: StagingCommitEngine.FileFailure,
        remainingJobs: [StagingCommitEngine.FileJob],
        committedResults: [StagingCommitEngine.FileResult],
        context: IngestSessionContext,
        receiptWriter: ReceiptWriter
    ) throws {
        let committedBeforeFailureCount = committedResults
            .filter { $0.disposition == .committed }
            .count

        try receiptWriter.append(eventType: .error, phase: .commit, data: [
            "path": failure.relativePath,
            "staging_path": context.relativeToDestination(failure.stagingPath),
            "attempted_final_path": context.relativeToDestination(failure.attemptedFinalPath ?? failure.plannedFinalPath),
            "error": failure.message,
            "committed_before_failure_count": committedBeforeFailureCount,
            "remaining_after_failure_count": remainingJobs.count + 1,
        ])
    }
}
