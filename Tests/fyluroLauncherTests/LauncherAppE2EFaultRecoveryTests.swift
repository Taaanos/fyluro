import Foundation
import XCTest
@testable import FyluroCore
@testable import fyluroLauncher

extension LauncherAppE2ETests {
    func testAppE2EFaultInjectionScenariosAndFailurePostRunActions() throws {
        let tempRoot = try makeTempDirectory(prefix: "fyluro-launcher-app-e2e-faults-")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let source = repoRoot.appendingPathComponent("Tests/TestingDirs/SD_CARD1", isDirectory: true)

        let copyFailure = try runLauncherImport(
            source: source,
            destination: tempRoot.appendingPathComponent("copy-fail", isDirectory: true),
            label: "E2E-015-copy",
            environmentOverrides: [
                "FYLURO_TEST_FAIL_COPY_ON_NTH_FILE": "2",
                "FYLURO_TEST_FAIL_COPY_ERROR_MESSAGE": "Simulated destination disconnect during copy",
            ]
        )
        XCTAssertEqual(copyFailure.viewModel.uiState, .failure)
        XCTAssertTrue(copyFailure.viewModel.failureReason.contains("disconnect"), "Expected disconnect failure reason")
        assertErrorPhaseExists(copyFailure.receiptEvents, expectedPhase: "copy", label: "E2E-015-copy")
        let revealedCountBefore = copyFailure.finder.revealedURLs.count
        copyFailure.viewModel.openDestination()
        copyFailure.viewModel.openReceipt()
        let expectedReceiptOpenPath = try XCTUnwrap(copyFailure.viewModel.preferredReceiptOpenPath)
        let revealed = Array(copyFailure.finder.revealedURLs.dropFirst(revealedCountBefore)).map { urls in
            urls.map { $0.standardizedFileURL.path }
        }
        XCTAssertEqual(revealed, [
            [copyFailure.destination.standardizedFileURL.path],
            [URL(fileURLWithPath: expectedReceiptOpenPath).standardizedFileURL.path],
        ])

        let commitFailure = try runLauncherImport(
            source: source,
            destination: tempRoot.appendingPathComponent("commit-fail", isDirectory: true),
            label: "E2E-015-commit",
            environmentOverrides: [
                "FYLURO_TEST_FAIL_COMMIT_ON_NTH_FILE": "1",
                "FYLURO_TEST_FAIL_COMMIT_ERROR_MESSAGE": "Simulated destination disconnect during commit",
            ]
        )
        XCTAssertEqual(commitFailure.viewModel.uiState, .failure)
        assertErrorPhaseExists(commitFailure.receiptEvents, expectedPhase: "commit", label: "E2E-015-commit")
        XCTAssertTrue(eventTypes(in: commitFailure.receiptEvents).contains("COMMIT_STARTED"))

        let preflightSpaceFailure = try runLauncherImport(
            source: source,
            destination: tempRoot.appendingPathComponent("preflight-space-fail", isDirectory: true),
            label: "E2E-034",
            environmentOverrides: [
                "FYLURO_TEST_FORCE_INSUFFICIENT_DISK_SPACE": "1",
            ]
        )
        XCTAssertEqual(preflightSpaceFailure.viewModel.uiState, .failure)
        XCTAssertTrue(preflightSpaceFailure.viewModel.failureReason.contains("insufficient free space"))
        assertErrorPhaseExists(preflightSpaceFailure.receiptEvents, expectedPhase: "copy", label: "E2E-034")
        XCTAssertFalse(
            eventTypes(in: preflightSpaceFailure.receiptEvents).contains("VERIFY_COMPLETED"),
            "E2E-034 should abort before any copy/verify work begins"
        )
        XCTAssertFalse(
            eventTypes(in: preflightSpaceFailure.receiptEvents).contains("COMMIT_STARTED"),
            "E2E-034 should abort before any commit work begins"
        )

        let receiptFailover = try runLauncherImport(
            source: source,
            destination: tempRoot.appendingPathComponent("receipt-failover", isDirectory: true),
            label: "E2E-017",
            environmentOverrides: [
                "FYLURO_TEST_RECEIPT_FAIL_DEST_APPEND_AT_EVENT_INDEX": "3",
            ]
        )
        XCTAssertEqual(receiptFailover.viewModel.uiState, .success)
        let transitions = arrayValue(receiptFailover.summaryData["receipt_sink_transitions"])
        let receiptPaths = arrayValue(receiptFailover.summaryData["receipt_paths"])
        XCTAssertGreaterThanOrEqual(transitions.count, 1, "E2E-017 should record sink transition")
        XCTAssertGreaterThanOrEqual(receiptPaths.count, 2, "E2E-017 should include destination and fallback receipt paths")

        let verifyFailure = try runLauncherImport(
            source: source,
            destination: tempRoot.appendingPathComponent("verify-fail", isDirectory: true),
            label: "E2E-018",
            environmentOverrides: [
                "FYLURO_TEST_CORRUPT_STAGING_BEFORE_VERIFY": "1",
            ]
        )
        XCTAssertEqual(verifyFailure.viewModel.uiState, .failure)
        assertErrorPhaseExists(verifyFailure.receiptEvents, expectedPhase: "verify", label: "E2E-018")
        XCTAssertFalse(eventTypes(in: verifyFailure.receiptEvents).contains("COMMIT_STARTED"), "E2E-018 should stop before commit")
        XCTAssertFalse(eventTypes(in: verifyFailure.receiptEvents).contains("FILE_COMMITTED"), "E2E-018 should stop before commit")
    }

    func testAppE2ECrashRestartRecoveryAndStopFlow() throws {
        let tempRoot = try makeTempDirectory(prefix: "fyluro-launcher-app-e2e-recovery-")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let source = repoRoot.appendingPathComponent("Tests/TestingDirs/SD_CARD1", isDirectory: true)
        let destination = tempRoot.appendingPathComponent("recovery-dest", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)

        // In-process stopIngest() sets cooperative cancellation checked after this sleep;
        // 3s gives >60x margin over the 20ms poll loop without wasting 27s per run.
        let recoveryViewModel = makeViewModel(cliEnvironmentOverrides: [
            "FYLURO_TEST_SLEEP_BEFORE_COMMIT_SECONDS": "3",
        ])
        recoveryViewModel.sourcePath = source.path
        recoveryViewModel.destinationPath = destination.path
        XCTAssertTrue(waitUntil(timeout: 60) { recoveryViewModel.isImportReady })

        recoveryViewModel.startIngest()

        XCTAssertTrue(waitUntil(timeout: 120) {
            guard let receiptPath = activeReceiptPath(viewModel: recoveryViewModel, destination: destination) else {
                return false
            }
            guard let text = try? String(contentsOfFile: receiptPath, encoding: .utf8) else {
                return false
            }
            return text.contains("\"event_type\":\"VERIFY_COMPLETED\"") && !text.contains("\"event_type\":\"COMMIT_STARTED\"")
        }, "Timed out waiting for pre-commit verified state before stop")

        recoveryViewModel.stopIngest()

        XCTAssertTrue(waitUntil(timeout: 120) {
            recoveryViewModel.uiState == .failure && !recoveryViewModel.isRunning
        }, "Stop flow did not finish")
        XCTAssertTrue(recoveryViewModel.wasStoppedByUser)
        XCTAssertEqual(recoveryViewModel.failureTitle, "Import Stopped")

        let stopReceiptPath = resolveReceiptPath(viewModel: recoveryViewModel, destination: destination)
        guard let stopReceiptPath else {
            XCTFail("Stop flow should expose a receipt path")
            return
        }
        let stopEvents = try loadReceiptEvents(path: stopReceiptPath)
        let retainedStagingPath = inferRetainedStagingSessionPath(events: stopEvents, destination: destination)
        XCTAssertNotNil(retainedStagingPath, "Stop flow should retain a staging session path")
        if let retainedStagingPath {
            let retainedURL = URL(fileURLWithPath: retainedStagingPath, isDirectory: true)
            var isDirectory: ObjCBool = false
            XCTAssertTrue(FileManager.default.fileExists(atPath: retainedStagingPath, isDirectory: &isDirectory))
            XCTAssertTrue(isDirectory.boolValue)
            let enumerator = FileManager.default.enumerator(
                at: retainedURL,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: []
            )
            var regularFileCount = 0
            while let item = enumerator?.nextObject() as? URL {
                if (try? item.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                    regularFileCount += 1
                }
            }
            XCTAssertGreaterThanOrEqual(regularFileCount, 1, "Retained staging should include copied files")
        }

        let expectedSourceFileCount = try fileManifest(root: source).count
        XCTAssertEqual(expectedSourceFileCount, 11, "Expected 11 files in SD_CARD1")

        let recoveryRun = try runLauncherImport(
            source: source,
            destination: destination,
            label: "E2E-022-recovery"
        )
        XCTAssertEqual(recoveryRun.viewModel.uiState, .success)
        let recoveryTotals = totalsByOutcome(from: recoveryRun.summaryData)
        XCTAssertEqual(intValue(recoveryTotals["committed"]), expectedSourceFileCount, "Recovery run should commit all files")
        XCTAssertEqual(intValue(recoveryTotals["errors"]), 0, "Recovery run should finish with zero errors")

        let rerun = try runLauncherImport(
            source: source,
            destination: destination,
            label: "E2E-022-rerun"
        )
        XCTAssertEqual(rerun.viewModel.uiState, .success)
        XCTAssertTrue(rerun.viewModel.isIdempotentRerun)
        let totals = totalsByOutcome(from: rerun.summaryData)
        XCTAssertEqual(intValue(totals["committed"]), 0)
        XCTAssertGreaterThan(intValue(totals["duplicate_not_copied"]), 0)
    }
}
