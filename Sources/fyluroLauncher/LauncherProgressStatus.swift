import Foundation

struct LauncherProgressCounters: Equatable {
    private(set) var scannedCandidateCount = 0
    private(set) var plannedStageAndCommitCount = 0
    private(set) var duplicateNotCopiedCount = 0
    private(set) var copiedCount = 0
    private(set) var verifiedCount = 0
    private(set) var committedCount = 0
    private(set) var preferredTotalCount: Int?
    private(set) var fallbackTotalCount: Int?

    var totalCount: Int? {
        preferredTotalCount ?? fallbackTotalCount
    }

    @discardableResult
    mutating func apply(_ update: ParsedReceiptUpdate) -> Bool {
        var progressChanged = false

        if let scanned = update.scannedCandidateCount {
            let normalized = max(scanned, 0)
            if normalized > scannedCandidateCount {
                scannedCandidateCount = normalized
                progressChanged = true
            }
            preferredTotalCount = maxOptional(preferredTotalCount, normalized)
        }

        if let planned = update.plannedStageAndCommit {
            let normalized = max(planned, 0)
            if normalized > plannedStageAndCommitCount {
                plannedStageAndCommitCount = normalized
                progressChanged = true
            }
        }

        if let duplicates = update.duplicateNotCopied {
            let normalized = max(duplicates, 0)
            if normalized > duplicateNotCopiedCount {
                duplicateNotCopiedCount = normalized
                progressChanged = true
            }
        }

        let hasPlanTotals = update.plannedStageAndCommit != nil || update.duplicateNotCopied != nil || fallbackTotalCount != nil
        if hasPlanTotals {
            let fallback = max(plannedStageAndCommitCount + duplicateNotCopiedCount, 0)
            fallbackTotalCount = maxOptional(fallbackTotalCount, fallback)
        }

        if update.copiedIncrement > 0 {
            copiedCount += update.copiedIncrement
            progressChanged = true
        }
        if update.verifiedIncrement > 0 {
            verifiedCount += update.verifiedIncrement
            progressChanged = true
        }
        if update.committedIncrement > 0 {
            committedCount += update.committedIncrement
            progressChanged = true
        }

        clampCounters()
        return progressChanged
    }

    private mutating func clampCounters() {
        guard let totalCount else {
            return
        }

        copiedCount = min(copiedCount, totalCount)
        verifiedCount = min(verifiedCount, totalCount)
        committedCount = min(committedCount, totalCount)
    }

    private func maxOptional(_ current: Int?, _ candidate: Int) -> Int {
        if let current {
            return max(current, candidate)
        }
        return candidate
    }
}

