import Combine
import Foundation
import FyluroCore
import FyluroEngine
import XCTest
@testable import fyluroLauncher

final class LauncherImportPresentationTests: XCTestCase {
    private func assertMonotonic(_ values: [Double], scenario: String) {
        for index in 1..<values.count {
            XCTAssertGreaterThanOrEqual(
                values[index],
                values[index - 1] - 0.000_1,
                "\(scenario): progress jumped backwards at index \(index): \(values[index - 1]) -> \(values[index])"
            )
        }
    }

    func testProgressBarIsMonotonicAcrossFreshIncrementalRerunAndSameSizeCollision() {
        // Fresh card (0% duplicates)
        let fresh: [Double] = [
            LauncherImportPresentation.progressFraction(phase: .scan, totalCount: 100, copiedCount: 0, verifiedCount: 0, committedCount: 0, isSuccess: false, scanFraction: 0.0),
            LauncherImportPresentation.progressFraction(phase: .scan, totalCount: 100, copiedCount: 0, verifiedCount: 0, committedCount: 0, isSuccess: false, scanFraction: 1.0),
            LauncherImportPresentation.progressFraction(phase: .plan, totalCount: 100, copiedCount: 0, verifiedCount: 0, committedCount: 0, isSuccess: false, planFraction: 0.5, bytesCheckedExisting: 0, scannedTotalBytes: 1_000),
            LauncherImportPresentation.progressFraction(phase: .plan, totalCount: 100, copiedCount: 0, verifiedCount: 0, committedCount: 0, isSuccess: false, planFraction: 1.0, bytesCheckedExisting: 0, scannedTotalBytes: 1_000),
            LauncherImportPresentation.progressFraction(phase: .copy, totalCount: 100, copiedCount: 0, verifiedCount: 0, committedCount: 0, isSuccess: false, copyByteFraction: 0.0, bytesCheckedExisting: 0, scannedTotalBytes: 1_000, bytesToCopy: 1_000),
            LauncherImportPresentation.progressFraction(phase: .copy, totalCount: 100, copiedCount: 100, verifiedCount: 0, committedCount: 0, isSuccess: false, copyByteFraction: 1.0, bytesCheckedExisting: 0, scannedTotalBytes: 1_000, bytesToCopy: 1_000),
            LauncherImportPresentation.progressFraction(phase: .verify, totalCount: 100, copiedCount: 100, verifiedCount: 50, committedCount: 0, isSuccess: false, verifyByteFraction: 0.5, bytesCheckedExisting: 0, scannedTotalBytes: 1_000, bytesToCopy: 1_000),
            LauncherImportPresentation.progressFraction(phase: .verify, totalCount: 100, copiedCount: 100, verifiedCount: 100, committedCount: 0, isSuccess: false, verifyByteFraction: 1.0, bytesCheckedExisting: 0, scannedTotalBytes: 1_000, bytesToCopy: 1_000),
            LauncherImportPresentation.progressFraction(phase: .commit, totalCount: 100, copiedCount: 100, verifiedCount: 100, committedCount: 50, isSuccess: false, bytesCheckedExisting: 0, scannedTotalBytes: 1_000, bytesToCopy: 1_000),
            LauncherImportPresentation.progressFraction(phase: .finalize, totalCount: 100, copiedCount: 100, verifiedCount: 100, committedCount: 100, isSuccess: false, bytesCheckedExisting: 0, scannedTotalBytes: 1_000, bytesToCopy: 1_000),
            LauncherImportPresentation.progressFraction(phase: .finished, totalCount: 100, copiedCount: 100, verifiedCount: 100, committedCount: 100, isSuccess: true),
        ]
        assertMonotonic(fresh, scenario: "fresh")

        // 50% duplicate card
        let halfPlanEnd = LauncherImportPresentation.progressFraction(phase: .plan, totalCount: 50, copiedCount: 0, verifiedCount: 0, committedCount: 0, isSuccess: false, planFraction: 1.0, bytesCheckedExisting: 500, scannedTotalBytes: 1_000, bytesToCopy: 500)
        let halfCopyStart = LauncherImportPresentation.progressFraction(phase: .copy, totalCount: 50, copiedCount: 0, verifiedCount: 0, committedCount: 0, isSuccess: false, copyByteFraction: 0.0, bytesCheckedExisting: 500, scannedTotalBytes: 1_000, bytesToCopy: 500)
        XCTAssertEqual(halfPlanEnd, halfCopyStart, accuracy: 0.001)
        assertMonotonic([
            0.10,
            LauncherImportPresentation.progressFraction(phase: .plan, totalCount: 100, copiedCount: 0, verifiedCount: 0, committedCount: 0, isSuccess: false, planFraction: 0.5, bytesCheckedExisting: 250, scannedTotalBytes: 1_000),
            halfPlanEnd,
            halfCopyStart,
            LauncherImportPresentation.progressFraction(phase: .copy, totalCount: 50, copiedCount: 50, verifiedCount: 0, committedCount: 0, isSuccess: false, copyByteFraction: 1.0, bytesCheckedExisting: 500, scannedTotalBytes: 1_000, bytesToCopy: 500),
            LauncherImportPresentation.progressFraction(phase: .verify, totalCount: 50, copiedCount: 50, verifiedCount: 50, committedCount: 0, isSuccess: false, verifyByteFraction: 1.0, bytesCheckedExisting: 500, scannedTotalBytes: 1_000, bytesToCopy: 500),
            LauncherImportPresentation.progressFraction(phase: .commit, totalCount: 50, copiedCount: 50, verifiedCount: 50, committedCount: 50, isSuccess: false, bytesCheckedExisting: 500, scannedTotalBytes: 1_000, bytesToCopy: 500),
            1.0,
        ], scenario: "50% duplicate")

        // 93% duplicate card (incremental day offload)
        let ninetyThreePlanEnd = LauncherImportPresentation.progressFraction(phase: .plan, totalCount: 7, copiedCount: 0, verifiedCount: 0, committedCount: 0, isSuccess: false, planFraction: 1.0, bytesCheckedExisting: 930, scannedTotalBytes: 1_000, bytesToCopy: 70)
        let ninetyThreeCopyStart = LauncherImportPresentation.progressFraction(phase: .copy, totalCount: 7, copiedCount: 0, verifiedCount: 0, committedCount: 0, isSuccess: false, copyByteFraction: 0.0, bytesCheckedExisting: 930, scannedTotalBytes: 1_000, bytesToCopy: 70)
        XCTAssertEqual(ninetyThreePlanEnd, ninetyThreeCopyStart, accuracy: 0.001)
        XCTAssertGreaterThan(ninetyThreePlanEnd, 0.80)
        assertMonotonic([
            0.10,
            LauncherImportPresentation.progressFraction(phase: .plan, totalCount: 100, copiedCount: 0, verifiedCount: 0, committedCount: 0, isSuccess: false, planFraction: 0.5, bytesCheckedExisting: 465, scannedTotalBytes: 1_000),
            ninetyThreePlanEnd,
            ninetyThreeCopyStart,
            LauncherImportPresentation.progressFraction(phase: .copy, totalCount: 7, copiedCount: 7, verifiedCount: 0, committedCount: 0, isSuccess: false, copyByteFraction: 1.0, bytesCheckedExisting: 930, scannedTotalBytes: 1_000, bytesToCopy: 70),
            LauncherImportPresentation.progressFraction(phase: .verify, totalCount: 7, copiedCount: 7, verifiedCount: 7, committedCount: 0, isSuccess: false, verifyByteFraction: 1.0, bytesCheckedExisting: 930, scannedTotalBytes: 1_000, bytesToCopy: 70),
            LauncherImportPresentation.progressFraction(phase: .commit, totalCount: 7, copiedCount: 7, verifiedCount: 7, committedCount: 7, isSuccess: false, bytesCheckedExisting: 930, scannedTotalBytes: 1_000, bytesToCopy: 70),
            1.0,
        ], scenario: "93% duplicate")

        // 100% duplicate rerun (bytesToCopy == 0)
        assertMonotonic([
            0.10,
            LauncherImportPresentation.progressFraction(phase: .plan, totalCount: 100, copiedCount: 0, verifiedCount: 0, committedCount: 0, isSuccess: false, planFraction: 0.5, bytesCheckedExisting: 500, scannedTotalBytes: 1_000),
            LauncherImportPresentation.progressFraction(phase: .plan, totalCount: 100, copiedCount: 0, verifiedCount: 0, committedCount: 0, isSuccess: false, planFraction: 1.0, bytesCheckedExisting: 1_000, scannedTotalBytes: 1_000, bytesToCopy: 0),
            LauncherImportPresentation.progressFraction(phase: .commit, totalCount: 0, copiedCount: 0, verifiedCount: 0, committedCount: 0, isSuccess: false, bytesCheckedExisting: 1_000, scannedTotalBytes: 1_000, bytesToCopy: 0),
            LauncherImportPresentation.progressFraction(phase: .finalize, totalCount: 0, copiedCount: 0, verifiedCount: 0, committedCount: 0, isSuccess: false, bytesCheckedExisting: 1_000, scannedTotalBytes: 1_000, bytesToCopy: 0),
            1.0,
        ], scenario: "100% rerun")

        // 100% same-size collision (plan high-water cap prevents backward jump into copy)
        let collisionPlanPeak = LauncherImportPresentation.progressFraction(phase: .plan, totalCount: 100, copiedCount: 0, verifiedCount: 0, committedCount: 0, isSuccess: false, planFraction: 0.99, bytesCheckedExisting: 1_000, scannedTotalBytes: 1_000, bytesToCopy: nil)
        let collisionCopyStart = LauncherImportPresentation.progressFraction(phase: .copy, totalCount: 100, copiedCount: 0, verifiedCount: 0, committedCount: 0, isSuccess: false, copyByteFraction: 0.0, bytesCheckedExisting: 1_000, scannedTotalBytes: 1_000, bytesToCopy: 1_000, planHighWaterFraction: collisionPlanPeak)
        XCTAssertEqual(collisionPlanPeak, 0.86, accuracy: 0.001)
        XCTAssertEqual(collisionCopyStart, 0.86, accuracy: 0.001)
        assertMonotonic([
            0.10,
            collisionPlanPeak,
            collisionCopyStart,
            LauncherImportPresentation.progressFraction(phase: .copy, totalCount: 100, copiedCount: 100, verifiedCount: 0, committedCount: 0, isSuccess: false, copyByteFraction: 1.0, bytesCheckedExisting: 1_000, scannedTotalBytes: 1_000, bytesToCopy: 1_000, planHighWaterFraction: collisionPlanPeak),
            LauncherImportPresentation.progressFraction(phase: .verify, totalCount: 100, copiedCount: 100, verifiedCount: 100, committedCount: 0, isSuccess: false, verifyByteFraction: 1.0, bytesCheckedExisting: 1_000, scannedTotalBytes: 1_000, bytesToCopy: 1_000, planHighWaterFraction: collisionPlanPeak),
            LauncherImportPresentation.progressFraction(phase: .commit, totalCount: 100, copiedCount: 100, verifiedCount: 100, committedCount: 100, isSuccess: false, bytesCheckedExisting: 1_000, scannedTotalBytes: 1_000, bytesToCopy: 1_000, planHighWaterFraction: collisionPlanPeak),
            1.0,
        ], scenario: "100% same-size collision")
    }

    func testPlanAndPostPlanETACalculations() {
        let start = Date(timeIntervalSince1970: 10_000)

        // Suppressed before 1 second elapsed during plan.
        XCTAssertEqual(
            LauncherImportPresentation.estimatedRemainingText(
                now: start.addingTimeInterval(0.5),
                runStartedAt: start,
                phase: .plan,
                copiedCount: 0,
                progressFraction: 0.25,
                planStartedAt: start,
                planFraction: 0.5,
                planFilesChecked: 50
            ),
            "Estimating time remaining…"
        )

        // Active once >= 1 second elapsed and planFraction > 0.02.
        XCTAssertEqual(
            LauncherImportPresentation.estimatedRemainingText(
                now: start.addingTimeInterval(10.0),
                runStartedAt: start,
                phase: .plan,
                copiedCount: 0,
                progressFraction: 0.5,
                planStartedAt: start,
                planFraction: 0.5,
                planFilesChecked: 50
            ),
            "About 10 seconds remaining"
        )

        // Post-plan copy ETA uses transferStartedAt over [bandStart, 1.0].
        let copyStart = start.addingTimeInterval(100.0)
        XCTAssertEqual(
            LauncherImportPresentation.estimatedRemainingText(
                now: copyStart.addingTimeInterval(5.0),
                runStartedAt: start,
                phase: .copy,
                copiedCount: 5,
                progressFraction: 0.90,
                transferStartedAt: copyStart,
                transferBandStart: 0.80
            ),
            "About 5 seconds remaining"
        )
    }

    @MainActor
    func testViewModelPlanProgressDenominatorsAndThroughput() {
        let viewModel = LauncherViewModel(workspaceNotificationCenter: NotificationCenter())
        viewModel.runState = .running(stopRequested: false)
        viewModel.apply(.scanCompleted(
            candidates: 100,
            photos: 100,
            photoBytes: 1_000_000_000,
            videos: 0,
            videoBytes: 0,
            audios: 0,
            audioBytes: 0
        ))
        viewModel.apply(.phaseChanged(.plan))
        XCTAssertEqual(viewModel.importingProgressText, "Checking existing files…")
        XCTAssertEqual(viewModel.importingPhaseDescription, "Checking existing files…")

        viewModel.apply(.planProgress(
            filesChecked: 45,
            totalFiles: 100,
            duplicatesFound: 40,
            bytesCheckedExisting: 400_000_000,
            currentPath: "DCIM/IMG_0045.JPG"
        ))
        XCTAssertEqual(viewModel.importingProgressText, "45 of 100 items checked")
        XCTAssertEqual(viewModel.importingPhaseDescription, "40 already in library (hash-verified)")
        XCTAssertTrue(viewModel.shouldShowImportingThroughputToggle)
        XCTAssertEqual(viewModel.throughputTracker.activePhase, .check)
        XCTAssertEqual(viewModel.throughputTracker.totalCheckedBytes, 400_000_000)

        viewModel.apply(.planCompleted(
            plannedStageAndCommit: 10,
            duplicatesSkipped: 90,
            conflictsRenamed: 0,
            bytesToCopy: 100_000_000,
            directoriesToCreate: []
        ))
        XCTAssertEqual(viewModel.transferTotalCount, 10)

        viewModel.apply(.fileCopyStarted(path: "DCIM/IMG_0091.JPG", expectedBytes: 10_000_000))
        XCTAssertEqual(viewModel.importingProgressText, "1 of 10 items copied")
        XCTAssertEqual(viewModel.throughputTracker.activePhase, .copy)

        viewModel.apply(.phaseChanged(.verify))
        viewModel.apply(.fileVerified(path: "DCIM/IMG_0091.JPG"))
        XCTAssertEqual(viewModel.importingProgressText, "1 of 10 items verified")

        viewModel.apply(.fileCommitted(path: "DCIM/IMG_0091.JPG", finalPath: "/dest/IMG_0091.JPG"))
        XCTAssertEqual(viewModel.importingProgressText, "1 of 10 items added to library")
    }

    func testLauncherFormattersHandleHoursAndSubKilobyteCounts() {
        XCTAssertEqual(LauncherImportPresentation.elapsedValueText(milliseconds: 45_000), "45s")
        XCTAssertEqual(LauncherImportPresentation.elapsedValueText(milliseconds: 754_000), "12m 34s")
        XCTAssertEqual(LauncherImportPresentation.elapsedValueText(milliseconds: 3_900_000), "1h 05m")

        let subKB = LauncherFormatters.byteCount(512)
        XCTAssertTrue(subKB.contains("512"), "Expected byte value in '\(subKB)'")
        XCTAssertTrue(subKB.lowercased().contains("byte"), "Expected byte unit in '\(subKB)'")
        XCTAssertEqual(LauncherFormatters.transferRate(0.5), "0 B/s")
        XCTAssertEqual(LauncherFormatters.transferRate(.nan), "0 B/s")
    }

    func testProgressCountersUpdateMonotonicallyAndClamp() {
        var counters = LauncherProgressCounters()

        XCTAssertTrue(counters.recordScannedCandidates(2))
        XCTAssertFalse(counters.recordScannedCandidates(1))
        XCTAssertEqual(counters.scannedCandidateCount, 2)
        XCTAssertEqual(counters.totalCount, 2)

        XCTAssertTrue(counters.incrementCopied())
        XCTAssertTrue(counters.incrementCopied())
        XCTAssertTrue(counters.incrementCopied())
        XCTAssertEqual(counters.copiedCount, 2)

        XCTAssertTrue(counters.recordPlanTotals(stageAndCommit: 2, duplicatesSkipped: 1))
        XCTAssertEqual(counters.plannedStageAndCommitCount, 2)
        XCTAssertEqual(counters.duplicateNotCopiedCount, 1)
        XCTAssertEqual(counters.totalCount, 2)

        XCTAssertTrue(counters.incrementVerified())
        XCTAssertTrue(counters.incrementVerified())
        XCTAssertTrue(counters.incrementVerified())
        XCTAssertEqual(counters.verifiedCount, 2)

        XCTAssertTrue(counters.incrementCommitted())
        XCTAssertTrue(counters.incrementCommitted())
        XCTAssertTrue(counters.incrementCommitted())
        XCTAssertEqual(counters.committedCount, 2)
    }

    @MainActor
    func testReceiptPipelineSuppressesRedundantPublishedNotificationsAndIgnoresReceiptLineAppended() {
        let viewModel = LauncherViewModel(workspaceNotificationCenter: NotificationCenter())
        viewModel.runState = .running(stopRequested: false)

        var changeCount = 0
        let cancellable = viewModel.objectWillChange.sink { _ in
            changeCount += 1
        }
        defer { cancellable.cancel() }

        // Unused receipt line events must not publish to SwiftUI.
        viewModel.apply(.receiptLineAppended(line: "{\"event\":\"FILE_COPIED\"}"))
        viewModel.apply(.receiptLineAppended(line: "{\"event\":\"FILE_VERIFIED\"}"))
        XCTAssertEqual(changeCount, 0)

        // First phase/path/status writes publish; identical repeats do not.
        viewModel.recordPhase(.copy)
        _ = viewModel.recordCurrentFilePath("DCIM/IMG_0001.JPG")
        viewModel.updateRunningStatus()
        let afterInitial = changeCount
        XCTAssertGreaterThan(afterInitial, 0)

        viewModel.recordPhase(.copy)
        XCTAssertFalse(viewModel.recordCurrentFilePath("DCIM/IMG_0001.JPG"))
        viewModel.updateRunningStatus()
        XCTAssertEqual(changeCount, afterInitial)

        // Unchanged scan metrics and clamped counters must not republish.
        viewModel.recordScanMetrics(
            isCompleted: false,
            filesChecked: 10,
            bytesChecked: 1000,
            candidates: 5,
            photos: 5,
            photoBytes: 1000,
            videos: 0,
            videoBytes: 0,
            audios: 0,
            audioBytes: 0,
            currentPath: "DCIM/IMG_0001.JPG"
        )
        let afterFirstScan = changeCount
        XCTAssertGreaterThan(afterFirstScan, afterInitial)

        viewModel.recordScanMetrics(
            isCompleted: false,
            filesChecked: 10,
            bytesChecked: 1000,
            candidates: 5,
            photos: 5,
            photoBytes: 1000,
            videos: 0,
            videoBytes: 0,
            audios: 0,
            audioBytes: 0,
            currentPath: "DCIM/IMG_0001.JPG"
        )
        XCTAssertEqual(changeCount, afterFirstScan)

        // Progress counter clamping stops publishing once copied == totalCount.
        viewModel.updateProgressCounters { counters in
            var changed = false
            for _ in 0..<5 {
                changed = counters.incrementCopied() || changed
            }
            return changed
        }
        let afterClamped = changeCount
        XCTAssertEqual(viewModel.copiedCount, 5)
        viewModel.updateProgressCounters { $0.incrementCopied() }
        XCTAssertEqual(changeCount, afterClamped)
    }
}
