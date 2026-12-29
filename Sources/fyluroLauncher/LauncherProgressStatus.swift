import Foundation

struct LauncherProgressCounters: Equatable {
    var scannedCandidateCount = 0
    var plannedStageAndCommitCount = 0
    var duplicateNotCopiedCount = 0
    var copiedCount = 0
    var verifiedCount = 0
    var committedCount = 0
    private(set) var preferredTotalCount: Int?
    private(set) var fallbackTotalCount: Int?

    var totalCount: Int? {
        preferredTotalCount ?? fallbackTotalCount
    }

    @discardableResult
    mutating func recordScannedCandidates(_ count: Int) -> Bool {
        let normalized = max(count, 0)
        let changed = normalized > scannedCandidateCount
        if changed {
            scannedCandidateCount = normalized
        }
        preferredTotalCount = maxOptional(preferredTotalCount, normalized)
        clampCounters()
        return changed
    }

    @discardableResult
    mutating func recordPlanTotals(stageAndCommit: Int, duplicatesSkipped: Int) -> Bool {
        var progressChanged = false

        let normalizedPlanned = max(stageAndCommit, 0)
        if normalizedPlanned > plannedStageAndCommitCount {
            plannedStageAndCommitCount = normalizedPlanned
            progressChanged = true
        }

        let normalizedDuplicates = max(duplicatesSkipped, 0)
        if normalizedDuplicates > duplicateNotCopiedCount {
            duplicateNotCopiedCount = normalizedDuplicates
            progressChanged = true
        }

        let fallback = max(plannedStageAndCommitCount + duplicateNotCopiedCount, 0)
        fallbackTotalCount = maxOptional(fallbackTotalCount, fallback)
        clampCounters()
        return progressChanged
    }

    @discardableResult
    mutating func incrementCopied() -> Bool {
        copiedCount += 1
        clampCounters()
        return true
    }

    @discardableResult
    mutating func incrementVerified() -> Bool {
        verifiedCount += 1
        clampCounters()
        return true
    }

    @discardableResult
    mutating func incrementCommitted() -> Bool {
        committedCount += 1
        clampCounters()
        return true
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

