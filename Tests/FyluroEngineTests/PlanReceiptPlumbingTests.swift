import Foundation
import PDFKit
import XCTest
@testable import FyluroCore
@testable import FyluroEngine

final class PlanReceiptPlumbingTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        tempRoot = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("fyluro-plan-receipt-plumbing-\(UUID().uuidString.lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
    }

    func testWithinCardCollisionPreservesConflictsRenamedInReceiptSummaryAndPDF() throws {
        let source = tempRoot.appendingPathComponent("source", isDirectory: true)
        let dirA = source.appendingPathComponent("DCIM/100", isDirectory: true)
        let dirB = source.appendingPathComponent("DCIM/101", isDirectory: true)
        try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)
        try Data("first-content-aaa".utf8).write(to: dirA.appendingPathComponent("IMG_0001.JPG"))
        try Data("second-content-bbb".utf8).write(to: dirB.appendingPathComponent("IMG_0001.JPG"))

        let dest = tempRoot.appendingPathComponent("dest", isDirectory: true)
        let request = makeRequest(source: source, dest: dest, writePDF: true)
        let result = try IngestSession(request: request, logger: NoopIngestLogger(), faultInjection: .none).run()

        XCTAssertEqual(result.finalStatus, "completed")
        XCTAssertEqual(result.counts.committed, 2)
        XCTAssertEqual(result.counts.conflictsRenamed, 1)

        let events = try readReceiptEvents(atPath: result.receiptPath)
        let committed = events.filter {
            ($0["event_type"] as? String) == "FILE_COMMITTED"
                && (($0["data"] as? [String: Any])?["status"] as? String) == "committed"
        }
        let renamedCommitted = committed.filter {
            (($0["data"] as? [String: Any])?["collision_renamed"] as? Bool) == true
        }
        XCTAssertEqual(renamedCommitted.count, 1)
        XCTAssertEqual((renamedCommitted.first?["data"] as? [String: Any])?["collision_suffix"] as? Int, 1)

        let summaryData = try XCTUnwrap(events.last { ($0["event_type"] as? String) == "SUMMARY" }?["data"] as? [String: Any])
        let outcomes = try XCTUnwrap(summaryData["per_file_outcomes"] as? [[String: Any]])
        XCTAssertEqual(outcomes.filter { $0["collision_suffix"] as? Int == 1 }.count, 1)

        let pdfPath = try XCTUnwrap(result.pdfSummaryPath)
        let pdf = try XCTUnwrap(PDFDocument(url: URL(fileURLWithPath: pdfPath)))
        let text = (0..<pdf.pageCount).compactMap { pdf.page(at: $0)?.string }.joined(separator: "\n")
        XCTAssertTrue(text.contains("Renamed to Avoid Overwrite"))
        XCTAssertTrue(text.contains("IMG_0001-1.JPG"))
    }

    func testPlannedSuffixThatCollidesAtCommitCountsConflictOnce() throws {
        let source = tempRoot.appendingPathComponent("source", isDirectory: true)
        let dirA = source.appendingPathComponent("DCIM/100", isDirectory: true)
        let dirB = source.appendingPathComponent("DCIM/101", isDirectory: true)
        try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)
        try Data("file-one-aaa".utf8).write(to: dirA.appendingPathComponent("IMG_0001.JPG"))
        try Data("file-two-bbb".utf8).write(to: dirB.appendingPathComponent("IMG_0001.JPG"))

        let dest = tempRoot.appendingPathComponent("dest", isDirectory: true)
        let mtime = try XCTUnwrap(
            FileManager.default.attributesOfItem(atPath: dirA.appendingPathComponent("IMG_0001.JPG").path)[.modificationDate] as? Date
        )
        let calendar = Calendar(identifier: .gregorian)
        let year = calendar.component(.year, from: mtime)
        let month = calendar.component(.month, from: mtime)
        let leafDir = dest.appendingPathComponent(
            String(format: "%04d/%04d%02d/unknown-camera/Photos", year, year, month),
            isDirectory: true
        )
        try FileManager.default.createDirectory(at: leafDir, withIntermediateDirectories: true)
        // Pre-seed -1 so the second file (planned as -1) collides at commit and lands at -2.
        try Data("preseeded-one".utf8).write(to: leafDir.appendingPathComponent("IMG_0001-1.JPG"))

        let request = makeRequest(source: source, dest: dest, writePDF: false)
        let result = try IngestSession(request: request, logger: NoopIngestLogger(), faultInjection: .none).run()

        XCTAssertEqual(result.finalStatus, "completed")
        XCTAssertEqual(result.counts.committed, 2)
        XCTAssertEqual(result.counts.conflictsRenamed, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: leafDir.appendingPathComponent("IMG_0001-2.JPG").path))
    }

    func testAbortedRunInCopyDoesNotCountPlannedConflictsRenamed() throws {
        let source = tempRoot.appendingPathComponent("source", isDirectory: true)
        let dirA = source.appendingPathComponent("DCIM/100", isDirectory: true)
        let dirB = source.appendingPathComponent("DCIM/101", isDirectory: true)
        try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)
        try Data("first-content".utf8).write(to: dirA.appendingPathComponent("IMG_0001.JPG"))
        try Data("second-content".utf8).write(to: dirB.appendingPathComponent("IMG_0001.JPG"))

        let dest = tempRoot.appendingPathComponent("dest", isDirectory: true)
        let request = makeRequest(source: source, dest: dest, writePDF: false)
        var fault = IngestFaultInjection.none
        fault.failCopyOnNthFile = 1

        let result = try IngestSession(request: request, logger: NoopIngestLogger(), faultInjection: fault).run()
        XCTAssertEqual(result.finalStatus, "aborted")
        XCTAssertEqual(result.failurePhase, .copy)
        XCTAssertEqual(result.counts.conflictsRenamed, 0)
    }

    func testProcessPlannedFilesEmitsNoPlanTimeFileCommittedAndExcludesDuplicatesFromPlannedFinalFiles() throws {
        let source = tempRoot.appendingPathComponent("source", isDirectory: true)
        let dest = tempRoot.appendingPathComponent("dest", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)

        let dupURL = source.appendingPathComponent("DUP.JPG")
        let newURL = source.appendingPathComponent("NEW.JPG")
        let dupBytes = Data("dup".utf8)
        let newBytes = Data("new".utf8)
        try dupBytes.write(to: dupURL)
        try newBytes.write(to: newURL)

        let mtime = Date(timeIntervalSince1970: 1_708_516_800)
        let existingDupPath = dest.appendingPathComponent("2024/202402/cam/Photos/DUP.JPG").path
        let existingNewPath = dest.appendingPathComponent("2024/202402/cam/Photos/NEW.JPG").path
        let planner = DestinationPathPlanner()
        let plan = planner.plan(
            destRoot: dest,
            sessionID: "s-plan",
            files: [
                .init(
                    candidate: MediaCandidate(
                        absolutePath: dupURL.path,
                        relativePath: "DUP.JPG",
                        mediaType: .photo,
                        sizeBytes: Int64(dupBytes.count),
                        mtime: mtime,
                        photoMetadata: PhotoMetadata(captureDateTime: mtime, captureDateSource: .dateTimeOriginal, cameraMake: nil, cameraModel: "cam", cameraSerial: nil)
                    ),
                    cameraLabel: "cam",
                    sourceHash: "hash-dup"
                ),
                .init(
                    candidate: MediaCandidate(
                        absolutePath: newURL.path,
                        relativePath: "NEW.JPG",
                        mediaType: .photo,
                        sizeBytes: Int64(newBytes.count),
                        mtime: mtime,
                        photoMetadata: PhotoMetadata(captureDateTime: mtime, captureDateSource: .dateTimeOriginal, cameraMake: nil, cameraModel: "cam", cameraSerial: nil)
                    ),
                    cameraLabel: "cam",
                    sourceHash: "hash-new"
                ),
            ],
            existingFinalFiles: [
                existingDupPath: "hash-dup",
                existingNewPath: "different-hash",
            ]
        )

        for dryRun in [false, true] {
            let request = makeRequest(source: source, dest: dest, writePDF: false, dryRun: dryRun)
            let session = IngestSession(request: request, logger: NoopIngestLogger(), faultInjection: .none)
            let writer = try ReceiptWriter(destRoot: dest, sessionID: "s-plan-\(dryRun)")
            var state = IngestSessionState()
            let context = IngestSessionContext(request: request)

            _ = try session.processPlannedFiles(plan, context: context, state: &state, receiptWriter: writer)
            try writer.flush()

            XCTAssertEqual(state.outcomeTotals.duplicateNotCopied, 1)
            XCTAssertEqual(state.outcomeTotals.conflictsRenamed, dryRun ? 1 : 0)

            let touched = state.touchedPaths.payload(with: writer)
            let plannedFinal = touched["planned_final_files"] as? [String] ?? []
            XCTAssertFalse(plannedFinal.contains(existingDupPath))
            XCTAssertEqual(plannedFinal.count, 1)

            let events = try readReceiptEvents(atPath: writer.sink.path)
            let planCommitted = events.filter {
                ($0["event_type"] as? String) == "FILE_COMMITTED" && ($0["phase"] as? String) == "plan"
            }
            XCTAssertTrue(planCommitted.isEmpty)

            let dupSkipped = try XCTUnwrap(events.first { ($0["event_type"] as? String) == "DUPLICATE_SKIPPED" })
            XCTAssertEqual((dupSkipped["data"] as? [String: Any])?["hash_sha256_source"] as? String, "hash-dup")
        }
    }

    func testPDFReportBuilderExcludesDuplicatesAndUncommittedFilesFromRenamed() {
        let builder = PDFReceiptReportBuilder()
        let summary: [String: Any] = [
            "totals_by_outcome": [
                "copied": 1,
                "verified": 1,
                "committed": 1,
                "duplicate_not_copied": 1,
                "conflicts_renamed": 1,
                "errors": 0,
            ],
            "per_file_outcomes": [
                [
                    "path": "DCIM/A.JPG",
                    "media_type": "photo",
                    "outcome": "committed",
                    "executed": true,
                    "final_path": "/dest/2026/A-1.JPG",
                    "collision_suffix": 1,
                ],
                [
                    "path": "DCIM/B.JPG",
                    "media_type": "photo",
                    "outcome": "duplicate_not_copied",
                    "executed": true,
                    "final_path": "/dest/2026/B-1.JPG",
                    "collision_suffix": 1,
                ],
                [
                    "path": "DCIM/C.JPG",
                    "media_type": "photo",
                    "outcome": "stage_and_commit",
                    "executed": false,
                    "final_path": "/dest/2026/C-1.JPG",
                    "collision_suffix": 1,
                ],
            ],
        ]
        let scan = ScanSummary(
            candidates: [],
            photoCount: 3,
            videoCount: 0,
            photoBytes: 0,
            videoBytes: 0,
            filesInTypicalLocations: 3,
            filesOutsideTypicalLocations: 0,
            errors: []
        )

        let report = builder.build(input: PDFReceiptReportInput(
            sessionID: "s-pdf",
            sourcePath: "/source",
            destinationPath: "/dest",
            dryRun: false,
            receiptPath: "/dest/_ingest_receipts/s-pdf.ndjson",
            receiptSinkKind: "destination",
            generatedAt: Date(),
            finalStatus: "aborted",
            failurePhase: "copy",
            failureReason: "failed",
            summary: summary,
            scanSummary: scan
        ))

        XCTAssertEqual(report.renamedTotal, 1)
        XCTAssertEqual(report.renamed.map(\.finalPath), ["2026/A-1.JPG"])
    }

    private func makeRequest(
        source: URL,
        dest: URL,
        writePDF: Bool,
        dryRun: Bool = false
    ) -> IngestRequest {
        IngestRequest(
            sourceURL: source,
            destinationURL: dest,
            sourceResolution: "explicit",
            destinationResolution: "explicit",
            pathScheme: .default,
            dryRun: dryRun,
            writePDF: writePDF,
            maxParallelCopies: 1,
            jsonSummaryRequested: false,
            detectTimeoutSeconds: 60,
            pickSource: false,
            pickDestination: false
        )
    }

    private func readReceiptEvents(atPath path: String) throws -> [[String: Any]] {
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        return try String(decoding: data, as: UTF8.self)
            .split(separator: "\n")
            .compactMap { line in
                try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
            }
    }
}
