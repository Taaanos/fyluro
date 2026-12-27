import Foundation

struct LauncherImportPresentation {
    static func phaseDescription(for phase: LauncherPhase) -> String {
        switch phase {
        case .idle:
            return "Preparing import…"
        case .scan:
            return "Scanning source media…"
        case .plan:
            return "Checking existing files…"
        case .copy:
            return "Copying files…"
        case .verify:
            return "Verifying copied files…"
        case .commit:
            return "Adding files to library…"
        case .finalize, .finished:
            return "Writing receipt…"
        }
    }

    // Progress-bar band layout. Plan checks existing library files with live SHA-256
    // before Pass 1 (copy) and Pass 2 (verify) begin. Once bytesToCopy is known, the
    // copy/verify band rescales smoothly around bytesCheckedExisting vs. 2 * bytesToCopy
    // without ever jumping backwards.
    private static let scanBandTop = 0.10
    private static let basePlanBandSpan = 0.06
    private static let maxPlanBandWithWork = 0.86
    private static let transferBandTop = 0.94
    private static let commitBandTop = 0.98

    static func transferBandStart(
        bytesCheckedExisting: Int64,
        bytesToCopy: Int64?,
        planHighWaterFraction: Double? = nil
    ) -> Double {
        if let bytesToCopy, bytesToCopy == 0 {
            return transferBandTop
        }
        let checked = Double(max(bytesCheckedExisting, 0))
        let toCopy = Double(max(bytesToCopy ?? 0, 0))
        let totalWork = checked + 2.0 * toCopy
        let naturalPlanShare = totalWork > 0 ? checked / totalWork : 0.0
        let naturalPlanEnd = min(
            maxPlanBandWithWork,
            scanBandTop + max(basePlanBandSpan, naturalPlanShare * (transferBandTop - scanBandTop))
        )
        return min(maxPlanBandWithWork, max(naturalPlanEnd, planHighWaterFraction ?? 0.0))
    }

    static func progressFraction(
        phase: LauncherPhase,
        totalCount: Int?,
        copiedCount: Int,
        verifiedCount: Int,
        committedCount: Int,
        isSuccess: Bool,
        copyByteFraction: Double? = nil,
        verifyByteFraction: Double? = nil,
        scanFraction: Double? = nil,
        planFraction: Double? = nil,
        bytesCheckedExisting: Int64 = 0,
        scannedTotalBytes: Int64 = 0,
        bytesToCopy: Int64? = nil,
        planHighWaterFraction: Double? = nil
    ) -> Double {
        if isSuccess {
            return 1.0
        }

        let clampedScan = scanFraction.map { min(max($0, 0), 1) }
        let clampedPlan = planFraction.map { min(max($0, 0), 1) } ?? 0.0
        let planEnd = transferBandStart(
            bytesCheckedExisting: bytesCheckedExisting,
            bytesToCopy: bytesToCopy,
            planHighWaterFraction: planHighWaterFraction
        )
        let halfTransferSpan = max(transferBandTop - planEnd, 0.0) * 0.5

        switch phase {
        case .idle:
            return 0.0
        case .scan:
            guard let totalCount, totalCount > 0 else {
                return (clampedScan.map { $0 * scanBandTop }) ?? 0.05
            }
            return (clampedScan ?? 0.5) * scanBandTop
        case .plan:
            let baseProgress = scanBandTop + clampedPlan * basePlanBandSpan
            if scannedTotalBytes > 0 && bytesCheckedExisting > 0 {
                let checkedRatio = min(Double(bytesCheckedExisting) / Double(scannedTotalBytes), 1.0)
                let workFraction = checkedRatio / (2.0 - checkedRatio)
                let rawByteProgress = scanBandTop + workFraction * (transferBandTop - scanBandTop)
                let cap = (clampedPlan >= 1.0 && bytesToCopy == 0) ? transferBandTop : maxPlanBandWithWork
                return max(baseProgress, min(rawByteProgress, cap))
            }
            if clampedPlan >= 1.0 && bytesToCopy == 0 {
                return transferBandTop
            }
            return baseProgress
        case .copy:
            let copyProgress: Double
            if let copyByteFraction {
                copyProgress = min(max(copyByteFraction, 0), 1)
            } else if let totalCount, totalCount > 0 {
                let total = Double(totalCount)
                copyProgress = min(max(Double(copiedCount), 0), total) / total
            } else {
                copyProgress = 0.5
            }
            return planEnd + copyProgress * halfTransferSpan
        case .verify:
            let verifyProgress: Double
            if let verifyByteFraction {
                verifyProgress = min(max(verifyByteFraction, 0), 1)
            } else if let totalCount, totalCount > 0 {
                let total = Double(totalCount)
                verifyProgress = min(max(Double(verifiedCount), 0), total) / total
            } else {
                verifyProgress = 0.5
            }
            return planEnd + halfTransferSpan + verifyProgress * halfTransferSpan
        case .commit:
            if let bytesToCopy, bytesToCopy == 0 {
                return commitBandTop
            }
            guard let totalCount, totalCount > 0 else {
                return transferBandTop + 0.5 * (commitBandTop - transferBandTop)
            }
            let total = Double(totalCount)
            let committed = min(max(Double(committedCount), 0), total)
            return transferBandTop + (committed / total) * (commitBandTop - transferBandTop)
        case .finalize, .finished:
            return commitBandTop
        }
    }

    static func estimatedRemainingText(
        now: Date,
        runStartedAt: Date?,
        phase: LauncherPhase,
        copiedCount: Int,
        progressFraction: Double,
        planStartedAt: Date? = nil,
        planFraction: Double? = nil,
        planFilesChecked: Int = 0,
        transferStartedAt: Date? = nil,
        transferBandStart: Double? = nil
    ) -> String {
        if phase == .plan {
            guard let start = planStartedAt ?? runStartedAt,
                  planFilesChecked > 0,
                  let pf = planFraction,
                  pf > 0.02, pf < 0.995 else {
                return "Estimating time remaining…"
            }
            let elapsed = now.timeIntervalSince(start)
            guard elapsed >= 1.0 else {
                return "Estimating time remaining…"
            }
            let remainingSeconds = elapsed * ((1 - pf) / pf)
            return "About \(durationText(seconds: remainingSeconds)) remaining"
        }

        guard copiedCount > 0, phase != .scan else {
            return "Estimating time remaining…"
        }

        if let transferStartedAt,
           let bandStart = transferBandStart,
           bandStart < 0.995 {
            let postPlanElapsed = now.timeIntervalSince(transferStartedAt)
            let postPlanProgress = (progressFraction - bandStart) / (1.0 - bandStart)
            guard postPlanElapsed > 0, postPlanProgress > 0.02, postPlanProgress < 0.995 else {
                return "Estimating time remaining…"
            }
            let remainingSeconds = postPlanElapsed * ((1.0 - postPlanProgress) / postPlanProgress)
            return "About \(durationText(seconds: remainingSeconds)) remaining"
        }

        guard let runStartedAt else {
            return "Estimating time remaining…"
        }

        let elapsed = now.timeIntervalSince(runStartedAt)
        guard elapsed > 0, progressFraction > 0.02, progressFraction < 0.995 else {
            return "Estimating time remaining…"
        }

        let remainingSeconds = elapsed * ((1 - progressFraction) / progressFraction)
        return "About \(durationText(seconds: remainingSeconds)) remaining"
    }

    static func completionDurationText(milliseconds: Int) -> String {
        "Elapsed time \(elapsedValueText(milliseconds: milliseconds))"
    }

    static func elapsedValueText(milliseconds: Int) -> String {
        let seconds = Double(max(milliseconds, 0)) / 1_000.0
        let rounded = max(0, Int(seconds.rounded()))
        let minutes = rounded / 60
        let leftoverSeconds = rounded % 60

        if minutes == 0 {
            return "\(leftoverSeconds)s"
        }

        return String(format: "%dm %02ds", minutes, leftoverSeconds)
    }

    static func scanHeartbeatText(now: Date, lastProgressEventAt: Date?) -> String {
        guard let lastProgressEventAt else {
            return "Last activity: just now"
        }

        let secondsSinceLastActivity = max(0, Int(now.timeIntervalSince(lastProgressEventAt)))
        if secondsSinceLastActivity <= 2 {
            return "Last activity: just now"
        }
        if secondsSinceLastActivity <= 7 {
            return "Last activity: \(secondsSinceLastActivity)s ago"
        }

        return "Still scanning folders… Last activity \(elapsedValueText(milliseconds: secondsSinceLastActivity * 1_000)) ago"
    }

    private static func durationText(seconds: TimeInterval) -> String {
        let rounded = max(0, Int(seconds.rounded()))
        if rounded < 5 {
            return "a few seconds"
        }
        if rounded < 60 {
            return "\(rounded) seconds"
        }
        let minutes = rounded / 60
        let leftoverSeconds = rounded % 60
        if minutes >= 60 {
            let hours = minutes / 60
            let leftoverMinutes = minutes % 60
            if leftoverMinutes == 0 {
                return hours == 1 ? "1 hour" : "\(hours) hours"
            }
            return "\(hours)h \(leftoverMinutes)m"
        }
        if leftoverSeconds < 10 {
            return minutes == 1 ? "1 minute" : "\(minutes) minutes"
        }
        return "\(minutes)m \(leftoverSeconds)s"
    }
}
