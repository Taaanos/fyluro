import ArgumentParser
import Foundation
import FyluroCore
import FyluroEngine
import XCTest
@testable import fyluro

final class CLIEjectTests: XCTestCase {
    private final class StubVolumeEjector: VolumeEjecting, @unchecked Sendable {
        private let lock = NSLock()
        let volumesByPrefix: [(prefix: String, descriptor: SourceVolumeDescriptor)]
        let ejectOutcome: VolumeEjectOutcome
        private(set) var ejectedURLs: [URL] = []

        init(
            volumesByPrefix: [(prefix: String, descriptor: SourceVolumeDescriptor)],
            ejectOutcome: VolumeEjectOutcome
        ) {
            self.volumesByPrefix = volumesByPrefix
            self.ejectOutcome = ejectOutcome
        }

        func inspectVolume(for url: URL) -> SourceVolumeDescriptor? {
            let path = url.standardizedFileURL.path
            return volumesByPrefix.first { path.hasPrefix($0.prefix) }?.descriptor
        }

        func ejectVolume(at volumeURL: URL) -> VolumeEjectOutcome {
            lock.lock()
            ejectedURLs.append(volumeURL)
            lock.unlock()
            return ejectOutcome
        }
    }

    private func makeResult(
        finalStatus: String = "completed",
        dryRun: Bool = false,
        candidates: Int = 5,
        committed: Int = 5,
        duplicates: Int = 0,
        errors: Int = 0
    ) -> IngestSessionResult {
        let counts = IngestCounts(
            candidates: candidates,
            photos: candidates,
            videos: 0,
            copied: committed,
            verified: committed,
            committed: committed,
            duplicateNotCopied: duplicates,
            conflictsRenamed: 0,
            errors: errors
        )
        return IngestSessionResult(
            sessionID: "test-eject-session",
            finalStatus: finalStatus,
            dryRun: dryRun,
            receiptPath: "/Volumes/ARCHIVE/_ingest_receipts/test-eject-session.ndjson",
            receiptSink: "destination",
            stagingSessionPath: "/Volumes/ARCHIVE/_ingest_staging/test-eject-session",
            pdfSummaryPath: nil,
            failurePhase: finalStatus == "aborted" ? .copy : nil,
            failureReason: finalStatus == "aborted" ? "copy error" : nil,
            firstErrors: [],
            phaseTimings: [IngestPhaseTiming(phase: .scan, milliseconds: 10)],
            counts: counts,
            idempotency: IngestIdempotency(
                classification: dryRun ? "dry_run_not_applicable" : (finalStatus == "aborted" ? "unknown_due_to_failure" : (committed == 0 && duplicates > 0 ? "idempotent_rerun" : "new_files_committed")),
                newFilesCommitted: committed,
                duplicatesSkipped: duplicates
            )
        )
    }

    private let card = SourceVolumeDescriptor(
        volumePath: "/Volumes/SD_CARD",
        volumeName: "SD_CARD",
        isEjectable: true,
        isRemovable: true,
        isInternal: false,
        isRootFileSystem: false,
        isLocal: true,
        wholeDiskIdentifier: "disk4"
    )

    private let archive = SourceVolumeDescriptor(
        volumePath: "/Volumes/ARCHIVE",
        volumeName: "ARCHIVE",
        isEjectable: false,
        isRemovable: false,
        isInternal: false,
        isRootFileSystem: false,
        isLocal: true,
        wholeDiskIdentifier: "disk6"
    )

    func testParsesEjectFlag() throws {
        let withoutFlag = try FyluroCLI.parse([])
        XCTAssertFalse(withoutFlag.eject)

        let withFlag = try FyluroCLI.parse(["--eject"])
        XCTAssertTrue(withFlag.eject)
    }

    func testCoordinatorEjectsParentVolumeForSubfolderAndRendersHumanAndJSON() throws {
        let stub = StubVolumeEjector(
            volumesByPrefix: [
                ("/Volumes/SD_CARD", card),
                ("/Volumes/ARCHIVE", archive),
            ],
            ejectOutcome: .ejected
        )
        let result = makeResult()
        let report = CLISourceEjectCoordinator.run(
            result: result,
            sourceURL: URL(fileURLWithPath: "/Volumes/SD_CARD/DCIM", isDirectory: true),
            destinationURL: URL(fileURLWithPath: "/Volumes/ARCHIVE/Library", isDirectory: true),
            volumeEjector: stub
        )

        XCTAssertEqual(report, .ejected(volumePath: "/Volumes/SD_CARD", volumeName: "SD_CARD"))
        XCTAssertEqual(stub.ejectedURLs.map(\.path), ["/Volumes/SD_CARD"])

        let renderer = FinalSummaryRenderer()
        let human = renderer.renderHuman(result, exitCode: 0, ejectReport: report)
        XCTAssertTrue(human.contains("Eject: Card ejected. Safe to remove. (SD_CARD)"))

        let jsonString = renderer.renderJSON(result, exitCode: 0, ejectReport: report)
        let jsonData = try XCTUnwrap(jsonString.data(using: .utf8))
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: jsonData) as? [String: Any])
        let ejectObj = try XCTUnwrap(json["eject"] as? [String: Any])
        XCTAssertEqual(ejectObj["requested"] as? Bool, true)
        XCTAssertEqual(ejectObj["status"] as? String, "ejected")
        XCTAssertEqual(ejectObj["volume_path"] as? String, "/Volumes/SD_CARD")
        XCTAssertEqual(ejectObj["message"] as? String, "Card ejected. Safe to remove.")
    }

    func testCoordinatorReportsFailureWhileKeepingVerifiedExitCodeZero() throws {
        let stub = StubVolumeEjector(
            volumesByPrefix: [
                ("/Volumes/SD_CARD", card),
                ("/Volumes/ARCHIVE", archive),
            ],
            ejectOutcome: .failed(reason: "The volume is in use by another app or Finder.")
        )
        let result = makeResult()
        let report = CLISourceEjectCoordinator.run(
            result: result,
            sourceURL: URL(fileURLWithPath: "/Volumes/SD_CARD", isDirectory: true),
            destinationURL: URL(fileURLWithPath: "/Volumes/ARCHIVE", isDirectory: true),
            volumeEjector: stub
        )
        XCTAssertEqual(
            report,
            .failed(
                volumePath: "/Volumes/SD_CARD",
                volumeName: "SD_CARD",
                reason: "The volume is in use by another app or Finder."
            )
        )

        let exitCode = FyluroExitCode.resolve(finalStatus: result.finalStatus, failurePhase: result.failurePhase)
        XCTAssertEqual(exitCode, .success)

        let renderer = FinalSummaryRenderer()
        let human = renderer.renderHuman(result, exitCode: exitCode.rawValue, ejectReport: report)
        XCTAssertTrue(human.contains("Eject: Failed for SD_CARD"))
        XCTAssertTrue(human.contains("Volume left mounted."))

        let jsonString = renderer.renderJSON(result, exitCode: exitCode.rawValue, ejectReport: report)
        let jsonData = try XCTUnwrap(jsonString.data(using: .utf8))
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: jsonData) as? [String: Any])
        let ejectObj = try XCTUnwrap(json["eject"] as? [String: Any])
        XCTAssertEqual(ejectObj["status"] as? String, "failed")
        XCTAssertEqual(ejectObj["reason"] as? String, "The volume is in use by another app or Finder.")
    }

    func testCoordinatorSkipsOnErrorsZeroCandidatesAndDryRunWithoutEjecting() {
        let stub = StubVolumeEjector(
            volumesByPrefix: [
                ("/Volumes/SD_CARD", card),
                ("/Volumes/ARCHIVE", archive),
            ],
            ejectOutcome: .ejected
        )

        let withErrors = CLISourceEjectCoordinator.run(
            result: makeResult(errors: 1),
            sourceURL: URL(fileURLWithPath: "/Volumes/SD_CARD", isDirectory: true),
            destinationURL: URL(fileURLWithPath: "/Volumes/ARCHIVE", isDirectory: true),
            volumeEjector: stub
        )
        XCTAssertEqual(withErrors, .skipped(reason: .runHadErrors))

        let zeroMedia = CLISourceEjectCoordinator.run(
            result: makeResult(candidates: 0, committed: 0),
            sourceURL: URL(fileURLWithPath: "/Volumes/SD_CARD", isDirectory: true),
            destinationURL: URL(fileURLWithPath: "/Volumes/ARCHIVE", isDirectory: true),
            volumeEjector: stub
        )
        XCTAssertEqual(zeroMedia, .skipped(reason: .noVerifiedMedia))

        let dryRun = CLISourceEjectCoordinator.run(
            result: makeResult(dryRun: true),
            sourceURL: URL(fileURLWithPath: "/Volumes/SD_CARD", isDirectory: true),
            destinationURL: URL(fileURLWithPath: "/Volumes/ARCHIVE", isDirectory: true),
            volumeEjector: stub
        )
        XCTAssertEqual(dryRun, .skipped(reason: .dryRun))
        XCTAssertTrue(stub.ejectedURLs.isEmpty)
    }
}
