import Foundation
import PDFKit
import XCTest
@testable import FyluroCore
@testable import FyluroEngine

final class PDFReceiptExporterTests: XCTestCase {
    func testWriteProducesPDFFile() throws {
        let tempRoot = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("fyluro-pdf-receipt-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let receiptPath = tempRoot
            .appendingPathComponent("_ingest_receipts", isDirectory: true)
            .appendingPathComponent("session-123.ndjson", isDirectory: false)
            .path

        let summary = ScanSummary(
            candidates: [],
            photoCount: 0,
            videoCount: 0,
            photoBytes: 0,
            videoBytes: 0,
            filesInTypicalLocations: 0,
            filesOutsideTypicalLocations: 0,
            errors: []
        )

        let summaryData: [String: Any] = [
            "totals_by_outcome": ["copied": 0, "verified": 0, "committed": 0, "duplicate_not_copied": 0, "conflicts_renamed": 0, "errors": 0],
            "totals_by_media_type": ["photos": 0, "videos": 0],
            "phase_timings_ms": [],
            "path_scheme": "YYYY/YYYYMM/<Camera>/<Photos|Videos>/<filename> ; _unsorted/<Camera>/<Photos|Videos>/<filename>",
            "known_camera_file_count": 0,
            "unknown_camera_file_count": 0,
            "camera_labels": [],
            "date_range": ["start": "unknown", "end": "unknown"],
            "per_file_outcomes": [],
        ]

        let url = try PDFReceiptExporter(destinationRoot: tempRoot).write(
            sessionID: "session-123",
            sourcePath: "/source",
            destinationPath: "/dest",
            dryRun: true,
            receiptSink: ReceiptSink(kind: .destination, path: receiptPath),
            generatedAt: Date(),
            finalStatus: "completed",
            failurePhase: nil,
            failureReason: nil,
            summary: summaryData,
            scanSummary: summary
        )

        XCTAssertEqual(url.pathExtension, "pdf")
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        XCTAssertGreaterThan((attributes[.size] as? NSNumber)?.intValue ?? 0, 0)
        let document = try XCTUnwrap(PDFDocument(url: url))
        XCTAssertGreaterThanOrEqual(document.pageCount, 1)
    }

    func testFooterShowsShortSessionAndPageNumberOnEveryPage() throws {
        let tempRoot = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("fyluro-pdf-footer-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let sessionID = "0A1B2C3D-4E5F-6789-ABCD-EF0123456789"
        let outcomes: [[String: Any]] = (0..<120).map { index in
            [
                "path": "DCIM/100/IMG_\(index).JPG",
                "source_path": "/source/DCIM/100/IMG_\(index).JPG",
                "media_type": "photo",
                "outcome": "committed",
                "executed": true,
                "final_path": "/dest/2023/202311/camera-\(index)/Photos/IMG_\(index)-1.JPG",
                "collision_suffix": "-1",
            ]
        }
        let summaryData: [String: Any] = [
            "totals_by_outcome": ["copied": 120, "verified": 120, "committed": 120, "duplicate_not_copied": 0, "conflicts_renamed": 0, "errors": 0],
            "path_scheme": "YYYY/YYYYMM/<Camera>/<Photos|Videos>/<filename> ; _unsorted/<Camera>/<Photos|Videos>/<filename>",
            "per_file_outcomes": outcomes,
        ]
        let scan = ScanSummary(
            candidates: [],
            photoCount: 0,
            videoCount: 0,
            photoBytes: 0,
            videoBytes: 0,
            filesInTypicalLocations: 0,
            filesOutsideTypicalLocations: 0,
            errors: []
        )

        let url = try PDFReceiptExporter(destinationRoot: tempRoot).write(
            sessionID: sessionID,
            sourcePath: "/source",
            destinationPath: "/dest",
            dryRun: false,
            receiptSink: ReceiptSink(
                kind: .destination,
                path: tempRoot.appendingPathComponent("_ingest_receipts/\(sessionID).ndjson").path
            ),
            generatedAt: Date(),
            finalStatus: "completed",
            failurePhase: nil,
            failureReason: nil,
            summary: summaryData,
            scanSummary: scan
        )

        let document = try XCTUnwrap(PDFDocument(url: url))
        XCTAssertGreaterThan(document.pageCount, 1)
        for index in 0..<document.pageCount {
            let text = document.page(at: index)?.string ?? ""
            XCTAssertTrue(text.contains("Page \(index + 1)"), "Page \(index + 1) has no page number in its footer")
            XCTAssertTrue(text.contains("Session 0A1B2C3D"))
        }
    }

    func testBigCardPaginatesAndEndsExceptionListsWithAndNMoreLines() throws {
        let tempRoot = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("fyluro-pdf-bigcard-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        var outcomes: [[String: Any]] = []
        for index in 0..<2_000 {
            var entry: [String: Any] = [
                "path": "DCIM/\(index / 100)/IMG_\(index).JPG",
                "media_type": "photo",
                "outcome": "committed",
                "executed": true,
                "final_path": "/dest/2023/202311/camera-\(index / 5)/Photos/IMG_\(index)-1.JPG",
            ]
            if index < 300 { entry["collision_suffix"] = "-1" }
            outcomes.append(entry)
        }
        for index in 0..<400 {
            outcomes.append([
                "path": "DCIM/dup/IMG_\(index).JPG",
                "media_type": "photo",
                "outcome": "duplicate_not_copied",
                "executed": true,
                "final_path": "/dest/2022/202201/camera-old/Photos/IMG_\(index).JPG",
            ])
        }
        let summaryData: [String: Any] = [
            "totals_by_outcome": [
                "copied": 2_400, "verified": 2_400, "committed": 2_000,
                "duplicate_not_copied": 400, "conflicts_renamed": 300, "errors": 230,
            ],
            "path_scheme": "YYYY/YYYYMM/<Camera>/<Photos|Videos>/<filename> ; _unsorted/<Camera>/<Photos|Videos>/<filename>",
            "per_file_outcomes": outcomes,
        ]
        let scan = ScanSummary(
            candidates: [],
            photoCount: 2_400,
            videoCount: 0,
            photoBytes: 0,
            videoBytes: 0,
            filesInTypicalLocations: 0,
            filesOutsideTypicalLocations: 0,
            errors: (0..<230).map { ScanErrorRecord(path: "/source/DCIM/BAD_\($0).JPG", message: "Could not read file") }
        )

        let url = try PDFReceiptExporter(destinationRoot: tempRoot).write(
            sessionID: "BIG-CARD-0001",
            sourcePath: "/source",
            destinationPath: "/dest",
            dryRun: false,
            receiptSink: ReceiptSink(kind: .destination, path: tempRoot.appendingPathComponent("r.ndjson").path),
            generatedAt: Date(),
            finalStatus: "completed",
            failurePhase: nil,
            failureReason: nil,
            summary: summaryData,
            scanSummary: scan
        )

        let document = try XCTUnwrap(PDFDocument(url: url))
        let text = (0..<document.pageCount).compactMap { document.page(at: $0)?.string }.joined(separator: "\n")
        XCTAssertGreaterThan(document.pageCount, 3)
        XCTAssertTrue(text.contains("Needs Attention"), "needs-attention heading must use Title Case")
        XCTAssertTrue(text.contains("Renamed to Avoid Overwrite"), "renamed heading must use Title Case")
        XCTAssertTrue(text.contains("Destination Folders"), "destination folders heading must use Title Case")
        XCTAssertTrue(text.contains("and 30 more — see the .ndjson receipt"), "needs-a-look cap line missing")
        XCTAssertTrue(text.contains("and 100 more — see the .ndjson receipt"), "renamed cap line missing")
        XCTAssertTrue(text.contains("and 340 more folders"), "landed folders cap line missing")
        XCTAssertTrue(text.contains("Already in library (hash-verified): 400 files were not copied again"))
        XCTAssertFalse(text.contains("IMG_1999.JPG"), "a duplicate or late file must not be listed one by one")
        for index in 0..<document.pageCount {
            XCTAssertTrue((document.page(at: index)?.string ?? "").contains("Page \(index + 1)"))
        }
    }

    func testDestinationFoldersHeadingStaysAttachedToTableAcrossPageBreak() throws {
        let tempRoot = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("fyluro-pdf-landed-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let outcomes: [[String: Any]] = [
            [
                "path": "DCIM/100MSDCF/DSC00001.JPG",
                "media_type": "photo",
                "outcome": "committed",
                "executed": true,
                "final_path": "/Volumes/Jubi/Archive/2026/202611/ilce-7cm2/Photos/Non-RAW/DSC00001.JPG",
            ],
            [
                "path": "DCIM/100MSDCF/DSC00002.ARW",
                "media_type": "photo",
                "outcome": "committed",
                "executed": true,
                "final_path": "/Volumes/Jubi/Archive/2026/202611/ilce-7cm2/Photos/RAW/DSC00002.ARW",
            ],
            [
                "path": "PRIVATE/M4ROOT/CLIP/C0001.MP4",
                "media_type": "video",
                "outcome": "committed",
                "executed": true,
                "final_path": "/Volumes/Jubi/Archive/2026/202611/ilce-7cm2/Videos/C0001.MP4",
            ],
        ]
        let summaryData: [String: Any] = [
            "totals_by_outcome": ["copied": 3, "verified": 3, "committed": 3, "duplicate_not_copied": 0, "conflicts_renamed": 0, "errors": 0],
            "totals_by_media_type": ["photos": 2, "videos": 1],
            "path_scheme": "YYYY/YYYYMM/<Camera>/<Photos|Videos>/<filename>",
            "known_camera_file_count": 3,
            "unknown_camera_file_count": 0,
            "camera_labels": [["label": "ilce-7cm2", "file_count": 3]],
            "date_range": ["start": "2026-11-22T11:36:24Z", "end": "2026-11-23T19:51:06Z"],
            "per_file_outcomes": outcomes,
        ]
        let scan = ScanSummary(
            candidates: [],
            photoCount: 2,
            videoCount: 1,
            photoBytes: 1_000,
            videoBytes: 2_000,
            filesInTypicalLocations: 3,
            filesOutsideTypicalLocations: 0,
            errors: []
        )

        let url = try PDFReceiptExporter(destinationRoot: tempRoot).write(
            sessionID: "c2fc2705-5888-4bab-b698-db3f24a623e5",
            sourcePath: "/Volumes/Untitled",
            destinationPath: "/Volumes/Jubi/Archive",
            dryRun: false,
            receiptSink: ReceiptSink(kind: .destination, path: tempRoot.appendingPathComponent("receipt.ndjson").path),
            generatedAt: Date(),
            finalStatus: "completed",
            failurePhase: nil,
            failureReason: nil,
            summary: summaryData,
            scanSummary: scan
        )

        let document = try XCTUnwrap(PDFDocument(url: url))
        XCTAssertGreaterThan(document.pageCount, 1)
        let pageTexts = (0..<document.pageCount).map { document.page(at: $0)?.string ?? "" }
        let headingPageIndex = pageTexts.firstIndex { $0.contains("Destination Folders") }
        let tablePageIndex = pageTexts.firstIndex { $0.contains("2026/202611/ilce-7cm2/Photos/RAW") }
        let headingPage = try XCTUnwrap(headingPageIndex)
        XCTAssertGreaterThan(headingPage, 0)
        XCTAssertEqual(headingPageIndex, tablePageIndex)

        let dryRunURL = try PDFReceiptExporter(destinationRoot: tempRoot).write(
            sessionID: "c2fc2705-5888-4bab-b698-db3f24a623e6",
            sourcePath: "/Volumes/Untitled",
            destinationPath: "/Volumes/Jubi/Archive",
            dryRun: true,
            receiptSink: ReceiptSink(kind: .destination, path: tempRoot.appendingPathComponent("dry-run.ndjson").path),
            generatedAt: Date(),
            finalStatus: "completed",
            failurePhase: nil,
            failureReason: nil,
            summary: summaryData,
            scanSummary: scan
        )
        let dryRunDoc = try XCTUnwrap(PDFDocument(url: dryRunURL))
        let dryRunText = (0..<dryRunDoc.pageCount).compactMap { dryRunDoc.page(at: $0)?.string }.joined(separator: "\n")
        XCTAssertTrue(dryRunText.contains("Planned Destination Folders"))
    }

    func testMetricCardRectsFillUsableWidthOnPartialLastRow() {
        let originX: CGFloat = 48
        let usableWidth: CGFloat = 516
        let gap: CGFloat = 12
        let rects = PDFReceiptPageComposer.metricCardRects(
            count: 7,
            maxPerRow: 4,
            originX: originX,
            topY: 600,
            usableWidth: usableWidth,
            cardHeight: 80,
            gap: gap
        )

        XCTAssertEqual(rects.count, 7)
        // Row 0 has 4 cards spanning the full usable width.
        XCTAssertEqual(rects[0].minX, originX, accuracy: 0.01)
        XCTAssertEqual(rects[3].maxX, originX + usableWidth, accuracy: 0.01)
        // Row 1 has 3 cards spanning the full usable width without a trailing gap.
        XCTAssertEqual(rects[4].minX, originX, accuracy: 0.01)
        XCTAssertEqual(rects[6].maxX, originX + usableWidth, accuracy: 0.01)
        XCTAssertEqual(rects[4].width, rects[5].width, accuracy: 0.01)
        XCTAssertEqual(rects[5].width, rects[6].width, accuracy: 0.01)
        XCTAssertEqual(rects[4].maxY + gap, rects[0].minY, accuracy: 0.01)
    }

    func testAbortedPDFShowsVerifiedDuplicatesAndBytesCheckedExisting() {
        let builder = PDFReceiptReportBuilder()
        let scan = ScanSummary(
            candidates: [],
            photoCount: 10,
            videoCount: 0,
            photoBytes: 10_000_000,
            videoBytes: 0,
            filesInTypicalLocations: 10,
            filesOutsideTypicalLocations: 0,
            errors: []
        )

        let copyFailedSummary: [String: Any] = [
            "totals_by_outcome": [
                "copied": 1,
                "verified": 0,
                "committed": 0,
                "duplicate_not_copied": 7,
                "conflicts_renamed": 1,
                "errors": 1,
            ],
            "bytes_processed": 10_000_000,
            "bytes_checked_existing": 7_000_000,
            "per_file_outcomes": [
                [
                    "path": "DCIM/DUP.JPG",
                    "media_type": "photo",
                    "outcome": "duplicate_not_copied",
                    "executed": true,
                    "final_path": "/dest/2026/DUP.JPG",
                ],
            ],
        ]
        let copyFailedReport = builder.build(input: PDFReceiptReportInput(
            sessionID: "aborted-copy",
            sourcePath: "/source",
            destinationPath: "/dest",
            dryRun: false,
            receiptPath: "/dest/_ingest_receipts/aborted-copy.ndjson",
            receiptSinkKind: "destination",
            generatedAt: Date(),
            finalStatus: "aborted",
            failurePhase: "copy",
            failureReason: "Disk full",
            summary: copyFailedSummary,
            scanSummary: scan
        ))

        let alreadyMetric = copyFailedReport.metrics.first { $0.label == "Already in library" }
        XCTAssertEqual(alreadyMetric?.value, "7")
        XCTAssertEqual(alreadyMetric?.subtitle, "hash-verified")

        let renamedMetric = copyFailedReport.metrics.first { $0.label == "Renamed" }
        XCTAssertEqual(renamedMetric?.value, "1")
        XCTAssertEqual(renamedMetric?.subtitle, "same name, different content — kept both")

        let dataMetric = copyFailedReport.metrics.first { $0.label == "Data" }
        XCTAssertTrue(dataMetric?.subtitle?.contains("checked in library") ?? false)

        let scanFailedSummary: [String: Any] = [
            "totals_by_outcome": [
                "copied": 0,
                "verified": 0,
                "committed": 0,
                "duplicate_not_copied": 0,
                "conflicts_renamed": 0,
                "errors": 1,
            ],
            "bytes_processed": 0,
            "per_file_outcomes": [],
        ]
        let scanFailedReport = builder.build(input: PDFReceiptReportInput(
            sessionID: "aborted-scan",
            sourcePath: "/source",
            destinationPath: "/dest",
            dryRun: false,
            receiptPath: "/dest/_ingest_receipts/aborted-scan.ndjson",
            receiptSinkKind: "destination",
            generatedAt: Date(),
            finalStatus: "aborted",
            failurePhase: "scan",
            failureReason: "Unreadable card",
            summary: scanFailedSummary,
            scanSummary: scan
        ))

        let scanAlreadyMetric = scanFailedReport.metrics.first { $0.label == "Already in library" }
        XCTAssertEqual(scanAlreadyMetric?.value, "—")
        XCTAssertEqual(scanAlreadyMetric?.subtitle, "not completed")

        let scanRenamedMetric = scanFailedReport.metrics.first { $0.label == "Renamed" }
        XCTAssertEqual(scanRenamedMetric?.value, "—")
        XCTAssertEqual(scanRenamedMetric?.subtitle, "not completed")
    }

    func testPDFReportIncludesAndOmitsLibraryFileHashChangedAlertAndNeedsLook() {
        let builder = PDFReceiptReportBuilder()
        let scan = ScanSummary(
            candidates: [],
            photoCount: 1,
            videoCount: 0,
            photoBytes: 4096,
            videoBytes: 0,
            filesInTypicalLocations: 1,
            filesOutsideTypicalLocations: 0,
            errors: []
        )

        let cleanReport = builder.build(input: PDFReceiptReportInput(
            sessionID: "clean-pdf",
            sourcePath: "/source",
            destinationPath: "/dest",
            dryRun: false,
            receiptPath: "/dest/_ingest_receipts/clean-pdf.ndjson",
            receiptSinkKind: "destination",
            generatedAt: Date(),
            finalStatus: "completed",
            failurePhase: nil,
            failureReason: nil,
            summary: [
                "totals_by_outcome": ["copied": 1, "verified": 1, "committed": 1, "duplicate_not_copied": 0, "conflicts_renamed": 0, "errors": 0],
                "bytes_processed": 4096,
                "per_file_outcomes": [],
            ],
            scanSummary: scan
        ))
        XCTAssertTrue(cleanReport.alerts.isEmpty)
        XCTAssertTrue(cleanReport.needsLook.isEmpty)

        let warnedReport = builder.build(input: PDFReceiptReportInput(
            sessionID: "warned-pdf",
            sourcePath: "/source",
            destinationPath: "/dest",
            dryRun: false,
            receiptPath: "/dest/_ingest_receipts/warned-pdf.ndjson",
            receiptSinkKind: "destination",
            generatedAt: Date(),
            finalStatus: "completed",
            failurePhase: nil,
            failureReason: nil,
            summary: [
                "totals_by_outcome": ["copied": 1, "verified": 1, "committed": 1, "duplicate_not_copied": 0, "conflicts_renamed": 1, "errors": 0],
                "bytes_processed": 4096,
                "library_file_hash_changed_count": 1,
                "library_file_hash_changed": [
                    [
                        "path": "DCIM/A.JPG",
                        "final_path": "/dest/2026/202607/cam/Photos/A.JPG",
                        "receipt_session_id": "prior-sess",
                    ],
                ],
                "per_file_outcomes": [],
            ],
            scanSummary: scan
        ))
        XCTAssertEqual(warnedReport.alerts.count, 1)
        XCTAssertTrue(warnedReport.alerts[0].contains("1 existing library file changed"))
        XCTAssertEqual(warnedReport.needsLook.count, 1)
        XCTAssertEqual(warnedReport.needsLook[0].label, "Library file changed")
        XCTAssertEqual(warnedReport.needsLook[0].path, "2026/202607/cam/Photos/A.JPG")
        XCTAssertEqual(warnedReport.needsLook[0].note, "hash differs from prior receipt prior-sess")
    }

    func testPDFReportParsesFractionalSecondISO8601DateRange() {
        let builder = PDFReceiptReportBuilder()
        let scan = ScanSummary(
            candidates: [],
            photoCount: 1,
            videoCount: 0,
            photoBytes: 1024,
            videoBytes: 0,
            filesInTypicalLocations: 1,
            filesOutsideTypicalLocations: 0,
            errors: []
        )

        func dateRangeValue(start: String, end: String) -> String? {
            let report = builder.build(input: PDFReceiptReportInput(
                sessionID: "frac-date-test",
                sourcePath: "/source",
                destinationPath: "/dest",
                dryRun: false,
                receiptPath: "/dest/_ingest_receipts/frac-date-test.ndjson",
                receiptSinkKind: "destination",
                generatedAt: Date(),
                finalStatus: "completed",
                failurePhase: nil,
                failureReason: nil,
                summary: [
                    "totals_by_outcome": ["copied": 1, "verified": 1, "committed": 1, "duplicate_not_copied": 0, "conflicts_renamed": 0, "errors": 0],
                    "date_range": ["start": start, "end": end],
                    "per_file_outcomes": [],
                ],
                scanSummary: scan
            ))
            return report.inventoryRows.first { $0.0 == "Date range" }?.1
        }

        let sameDay = dateRangeValue(
            start: "2026-11-22T11:36:24.123Z",
            end: "2026-11-22T15:45:00.987Z"
        )
        XCTAssertNotNil(sameDay)
        XCTAssertTrue(sameDay?.contains("–") ?? false)
        XCTAssertFalse(sameDay?.contains("T11:36:24") ?? true)
        XCTAssertFalse(sameDay?.contains("T15:45:00") ?? true)

        let identical = dateRangeValue(
            start: "2026-11-22T11:36:24.123Z",
            end: "2026-11-22T11:36:24.123Z"
        )
        XCTAssertNotNil(identical)
        XCTAssertFalse(identical?.contains("–") ?? true)
        XCTAssertFalse(identical?.contains("T11:36:24") ?? true)

        let multiDay = dateRangeValue(
            start: "2026-11-22T11:36:24.123Z",
            end: "2026-11-23T19:51:06.456Z"
        )
        XCTAssertNotNil(multiDay)
        XCTAssertTrue(multiDay?.contains(" to ") ?? false)
        XCTAssertFalse(multiDay?.contains("T11:36:24") ?? true)
        XCTAssertFalse(multiDay?.contains("T19:51:06") ?? true)

        let mixed = dateRangeValue(
            start: "2026-11-22T11:36:24.500Z",
            end: "2026-11-23T19:51:06Z"
        )
        XCTAssertNotNil(mixed)
        XCTAssertTrue(mixed?.contains(" to ") ?? false)
        XCTAssertFalse(mixed?.contains("T11:36:24") ?? true)
        XCTAssertFalse(mixed?.contains("T19:51:06") ?? true)
    }

    func testPDFReportStripsPrivatePrefixSymmetricallyForRelativePaths() {
        let builder = PDFReceiptReportBuilder()
        let scan = ScanSummary(
            candidates: [],
            photoCount: 3,
            videoCount: 0,
            photoBytes: 3072,
            videoBytes: 0,
            filesInTypicalLocations: 3,
            filesOutsideTypicalLocations: 0,
            errors: []
        )

        // Case 1: destinationPath lacks /private, final_path has /private.
        let report1 = builder.build(input: PDFReceiptReportInput(
            sessionID: "private-case-1",
            sourcePath: "/source",
            destinationPath: "/var/folders/xx/dest",
            dryRun: false,
            receiptPath: "/var/folders/xx/dest/_ingest_receipts/private-case-1.ndjson",
            receiptSinkKind: "destination",
            generatedAt: Date(),
            finalStatus: "completed",
            failurePhase: nil,
            failureReason: nil,
            summary: [
                "totals_by_outcome": ["copied": 2, "verified": 2, "committed": 1, "duplicate_not_copied": 0, "conflicts_renamed": 1, "errors": 1],
                "library_file_hash_changed_count": 1,
                "library_file_hash_changed": [
                    [
                        "path": "DCIM/IMG_0001.JPG",
                        "final_path": "/private/var/folders/xx/dest/2026/202611/cam/Photos/IMG_0001.JPG",
                        "receipt_session_id": "prior-1",
                    ],
                ],
                "per_file_outcomes": [
                    [
                        "path": "DCIM/IMG_0001.JPG",
                        "media_type": "photo",
                        "outcome": "committed",
                        "executed": true,
                        "final_path": "/private/var/folders/xx/dest/2026/202611/cam/Photos/IMG_0001-1.JPG",
                        "collision_suffix": "-1",
                    ],
                    [
                        "path": "DCIM/IMG_0002.JPG",
                        "media_type": "photo",
                        "outcome": "failed",
                        "executed": false,
                        "final_path": "/private/var/folders/xx/dest/2026/202611/cam/Photos/IMG_0002.JPG",
                    ],
                ],
            ],
            scanSummary: scan
        ))
        XCTAssertEqual(report1.landed.first?.folder, "2026/202611/cam/Photos")
        XCTAssertEqual(report1.renamed.first?.finalPath, "2026/202611/cam/Photos/IMG_0001-1.JPG")
        XCTAssertEqual(
            report1.needsLook.first { $0.label == "Library file changed" }?.path,
            "2026/202611/cam/Photos/IMG_0001.JPG"
        )
        XCTAssertTrue(
            report1.needsLook.first { $0.label == "Not completed" }?.note?
                .contains("planned for 2026/202611/cam/Photos/IMG_0002.JPG") ?? false
        )

        // Case 2: destinationPath has /private and trailing slash, final_path lacks /private.
        let report2 = builder.build(input: PDFReceiptReportInput(
            sessionID: "private-case-2",
            sourcePath: "/source",
            destinationPath: "/private/tmp/dest/",
            dryRun: false,
            receiptPath: "/private/tmp/dest/_ingest_receipts/private-case-2.ndjson",
            receiptSinkKind: "destination",
            generatedAt: Date(),
            finalStatus: "completed",
            failurePhase: nil,
            failureReason: nil,
            summary: [
                "totals_by_outcome": ["copied": 1, "verified": 1, "committed": 1, "duplicate_not_copied": 0, "conflicts_renamed": 0, "errors": 0],
                "per_file_outcomes": [
                    [
                        "path": "DCIM/IMG_0003.JPG",
                        "media_type": "photo",
                        "outcome": "committed",
                        "executed": true,
                        "final_path": "/tmp/dest/2026/202611/cam/Photos/IMG_0003.JPG",
                    ],
                ],
            ],
            scanSummary: scan
        ))
        XCTAssertEqual(report2.landed.first?.folder, "2026/202611/cam/Photos")

        // Case 3: sibling path sharing prefix must not be stripped.
        let report3 = builder.build(input: PDFReceiptReportInput(
            sessionID: "private-case-3",
            sourcePath: "/source",
            destinationPath: "/tmp/dest",
            dryRun: false,
            receiptPath: "/tmp/dest/_ingest_receipts/private-case-3.ndjson",
            receiptSinkKind: "destination",
            generatedAt: Date(),
            finalStatus: "completed",
            failurePhase: nil,
            failureReason: nil,
            summary: [
                "totals_by_outcome": ["copied": 1, "verified": 1, "committed": 1, "duplicate_not_copied": 0, "conflicts_renamed": 0, "errors": 0],
                "per_file_outcomes": [
                    [
                        "path": "DCIM/IMG_0004.JPG",
                        "media_type": "photo",
                        "outcome": "committed",
                        "executed": true,
                        "final_path": "/private/tmp/dest-other/2026/Photos/IMG_0004.JPG",
                    ],
                ],
            ],
            scanSummary: scan
        ))
        XCTAssertEqual(report3.landed.first?.folder, "/private/tmp/dest-other/2026/Photos")
    }

    func testWriteRejectsSymlinksExistingPDFAndEscape() throws {
        let tempRoot = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("fyluro-pdf-safety-\(UUID().uuidString.lowercased())", isDirectory: true)
        let outsideRoot = tempRoot.appendingPathComponent("outside", isDirectory: true)
        let destRoot = tempRoot.appendingPathComponent("dest", isDirectory: true)
        try FileManager.default.createDirectory(at: outsideRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let scan = ScanSummary(
            candidates: [], photoCount: 0, videoCount: 0, photoBytes: 0, videoBytes: 0,
            filesInTypicalLocations: 0, filesOutsideTypicalLocations: 0, errors: []
        )
        let summaryData: [String: Any] = ["totals_by_outcome": [:], "per_file_outcomes": []]
        let exporter = PDFReceiptExporter(destinationRoot: destRoot)

        // _ingest_receipts symlink.
        try FileManager.default.createSymbolicLink(
            atPath: destRoot.appendingPathComponent("_ingest_receipts").path,
            withDestinationPath: outsideRoot.path
        )
        XCTAssertThrowsError(try exporter.write(
            sessionID: "s-dir",
            sourcePath: "/source",
            destinationPath: "/dest",
            dryRun: true,
            receiptSink: ReceiptSink(kind: .destination, path: destRoot.appendingPathComponent("_ingest_receipts/s-dir.ndjson").path),
            generatedAt: Date(),
            finalStatus: "completed",
            failurePhase: nil,
            failureReason: nil,
            summary: summaryData,
            scanSummary: scan
        )) { error in
            guard case SafeDestinationFileOpenerError.symlinkNotAllowed = error else {
                return XCTFail("Expected symlinkNotAllowed, got \(error)")
            }
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: outsideRoot.path), [])

        // Leaf .summary.pdf symlink and existing PDF no-overwrite.
        let cleanDest = tempRoot.appendingPathComponent("clean-dest", isDirectory: true)
        let receiptsDir = cleanDest.appendingPathComponent("_ingest_receipts", isDirectory: true)
        try FileManager.default.createDirectory(at: receiptsDir, withIntermediateDirectories: true)
        let cleanExporter = PDFReceiptExporter(destinationRoot: cleanDest)

        let outsideTarget = outsideRoot.appendingPathComponent("keep.pdf")
        try Data("keep".utf8).write(to: outsideTarget)
        try FileManager.default.createSymbolicLink(
            atPath: receiptsDir.appendingPathComponent("sym-leaf.summary.pdf").path,
            withDestinationPath: outsideTarget.path
        )
        XCTAssertThrowsError(try cleanExporter.write(
            sessionID: "sym-leaf",
            sourcePath: "/source",
            destinationPath: "/dest",
            dryRun: true,
            receiptSink: ReceiptSink(kind: .destination, path: receiptsDir.appendingPathComponent("sym-leaf.ndjson").path),
            generatedAt: Date(),
            finalStatus: "completed",
            failurePhase: nil,
            failureReason: nil,
            summary: summaryData,
            scanSummary: scan
        )) { error in
            guard case SafeDestinationFileOpenerError.symlinkNotAllowed = error else {
                return XCTFail("Expected symlinkNotAllowed, got \(error)")
            }
        }
        XCTAssertEqual(try Data(contentsOf: outsideTarget), Data("keep".utf8))

        let existingPDF = receiptsDir.appendingPathComponent("exists.summary.pdf")
        try Data("existing-pdf".utf8).write(to: existingPDF)
        XCTAssertThrowsError(try cleanExporter.write(
            sessionID: "exists",
            sourcePath: "/source",
            destinationPath: "/dest",
            dryRun: true,
            receiptSink: ReceiptSink(kind: .destination, path: receiptsDir.appendingPathComponent("exists.ndjson").path),
            generatedAt: Date(),
            finalStatus: "completed",
            failurePhase: nil,
            failureReason: nil,
            summary: summaryData,
            scanSummary: scan
        )) { error in
            XCTAssertEqual(error as? SafeDestinationFileOpenerError, .destinationNowExists)
        }
        XCTAssertEqual(try Data(contentsOf: existingPDF), Data("existing-pdf".utf8))
        let entries = try FileManager.default.contentsOfDirectory(atPath: receiptsDir.path)
        XCTAssertFalse(entries.contains { $0.hasSuffix(".pdf.tmp") })

        // Output path escaping destinationRoot.
        XCTAssertThrowsError(try cleanExporter.write(
            sessionID: "escape",
            sourcePath: "/source",
            destinationPath: "/dest",
            dryRun: true,
            receiptSink: ReceiptSink(kind: .destination, path: outsideRoot.appendingPathComponent("escape.ndjson").path),
            generatedAt: Date(),
            finalStatus: "completed",
            failurePhase: nil,
            failureReason: nil,
            summary: summaryData,
            scanSummary: scan
        )) { error in
            guard case SafeDestinationFileOpenerError.outsideDestinationRoot = error else {
                return XCTFail("Expected outsideDestinationRoot, got \(error)")
            }
        }
    }

    func testWriteLocalFallbackUsesFallbackRootAndRejectsSymlinks() throws {
        let tempRoot = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("fyluro-pdf-fallback-\(UUID().uuidString.lowercased())", isDirectory: true)
        let destRoot = tempRoot.appendingPathComponent("dest", isDirectory: true)
        let fallbackRoot = tempRoot.appendingPathComponent("fallback", isDirectory: true)
        let outsideRoot = tempRoot.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: destRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outsideRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let scan = ScanSummary(
            candidates: [], photoCount: 0, videoCount: 0, photoBytes: 0, videoBytes: 0,
            filesInTypicalLocations: 0, filesOutsideTypicalLocations: 0, errors: []
        )
        let summaryData: [String: Any] = ["totals_by_outcome": [:], "per_file_outcomes": []]
        let exporter = PDFReceiptExporter(destinationRoot: destRoot, fallbackRoot: fallbackRoot)

        let fallbackReceiptPath = fallbackRoot
            .appendingPathComponent("fyluro/_ingest_receipts/fb-ok.ndjson", isDirectory: false)
            .path
        let writtenURL = try exporter.write(
            sessionID: "fb-ok",
            sourcePath: "/source",
            destinationPath: "/dest",
            dryRun: true,
            receiptSink: ReceiptSink(kind: .localFallback, path: fallbackReceiptPath),
            generatedAt: Date(),
            finalStatus: "completed",
            failurePhase: nil,
            failureReason: nil,
            summary: summaryData,
            scanSummary: scan
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: writtenURL.path))

        let badFallbackRoot = tempRoot.appendingPathComponent("bad-fallback", isDirectory: true)
        try FileManager.default.createDirectory(at: badFallbackRoot, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            atPath: badFallbackRoot.appendingPathComponent("fyluro").path,
            withDestinationPath: outsideRoot.path
        )
        let badExporter = PDFReceiptExporter(destinationRoot: destRoot, fallbackRoot: badFallbackRoot)
        XCTAssertThrowsError(try badExporter.write(
            sessionID: "fb-sym",
            sourcePath: "/source",
            destinationPath: "/dest",
            dryRun: true,
            receiptSink: ReceiptSink(
                kind: .localFallback,
                path: badFallbackRoot.appendingPathComponent("fyluro/_ingest_receipts/fb-sym.ndjson").path
            ),
            generatedAt: Date(),
            finalStatus: "completed",
            failurePhase: nil,
            failureReason: nil,
            summary: summaryData,
            scanSummary: scan
        )) { error in
            guard case SafeDestinationFileOpenerError.symlinkNotAllowed = error else {
                return XCTFail("Expected symlinkNotAllowed, got \(error)")
            }
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: outsideRoot.path), [])
    }

    func testPDFReceiptTextRendererMemoizesFontsAndPreservesWidthMetrics() {
        let renderer = PDFReceiptTextRenderer()
        let style = PDFReceiptTextStyle(
            fontSize: 11.5,
            lineHeight: 15,
            color: pdfReceiptRGB(26, 31, 42),
            weight: .semibold
        )
        let firstFont = renderer.resolvedFont(size: style.fontSize, weight: style.weight)
        let countAfterFirst = PDFReceiptTextRenderer.cachedFontCountForTesting()
        let secondFont = renderer.resolvedFont(size: style.fontSize, weight: style.weight)
        let countAfterSecond = PDFReceiptTextRenderer.cachedFontCountForTesting()

        XCTAssertEqual(countAfterFirst, countAfterSecond)
        XCTAssertTrue(firstFont === secondFont)

        let firstWidth = renderer.singleLineWidth("2026/202611/ilce-7m4/Photos", style: style)
        let secondWidth = renderer.singleLineWidth("2026/202611/ilce-7m4/Photos", style: style)
        XCTAssertEqual(firstWidth, secondWidth)
        XCTAssertGreaterThan(firstWidth, 0)
    }
}
