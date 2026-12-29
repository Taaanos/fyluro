import Foundation
import FyluroCore
import FyluroEngine
import XCTest
@testable import fyluro

final class LibraryReceiptHashEvidenceTests: XCTestCase {
    private struct SeededRNG {
        var state: UInt64

        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    func testRelativeLibraryPathHandlesPrivatePrefixUnicodeCaseAndRejectsTraversal() {
        XCTAssertEqual(
            LibraryReceiptHashParser.relativeLibraryPath(
                finalPath: "/private/var/folders/dest/2026/202607/cam/Photos/IMG_0001.JPG",
                destinationRoot: "/var/folders/dest"
            ),
            "2026/202607/cam/photos/img_0001.jpg"
        )
        XCTAssertEqual(
            LibraryReceiptHashParser.relativeLibraryPath(
                finalPath: "/var/folders/dest/2026/Photos/cafe\u{0301}.jpg",
                destinationRoot: "/private/var/folders/dest/"
            ),
            LibraryReceiptHashParser.normalizedRelativeLibraryPath("2026/Photos/caf\u{00E9}.JPG")
        )
        XCTAssertNil(
            LibraryReceiptHashParser.relativeLibraryPath(
                finalPath: "/Volumes/Other/2026/IMG_0001.JPG",
                destinationRoot: "/Volumes/Dest"
            )
        )
        XCTAssertNil(
            LibraryReceiptHashParser.relativeLibraryPath(
                finalPath: "/Volumes/Dest",
                destinationRoot: "/Volumes/Dest"
            )
        )
        XCTAssertNil(
            LibraryReceiptHashParser.relativeLibraryPath(
                finalPath: "/Volumes/Dest/2026/../../etc/passwd",
                destinationRoot: "/Volumes/Dest"
            )
        )
    }

    func testMergePropertyPrecedenceIsDeterministicAcrossFixedSeed() {
        var rng = SeededRNG(state: 0x5725_0400)
        let baseDate = Date(timeIntervalSince1970: 1_750_000_000)
        let hashA = String(repeating: "a", count: 64)
        let hashB = String(repeating: "b", count: 64)

        for _ in 0..<200 {
            let t1 = baseDate.addingTimeInterval(Double(rng.next() % 5))
            let t2 = baseDate.addingTimeInterval(Double(rng.next() % 5))
            let e1: LibraryReceiptFileHash.SourceEventType = (rng.next() & 1) == 0 ? .fileCommitted : .duplicateSkipped
            let e2: LibraryReceiptFileHash.SourceEventType = (rng.next() & 1) == 0 ? .fileCommitted : .duplicateSkipped
            let s1 = "sess-\(rng.next() % 4)"
            let s2 = "sess-\(rng.next() % 4)"

            let lhs = LibraryReceiptFileHash(
                relativeLibraryPath: "2026/a.jpg",
                hashSHA256: hashA,
                sessionID: s1,
                recordedAt: t1,
                sourceEventType: e1
            )
            let rhs = LibraryReceiptFileHash(
                relativeLibraryPath: "2026/a.jpg",
                hashSHA256: hashB,
                sessionID: s2,
                recordedAt: t2,
                sourceEventType: e2
            )

            let mergedLR = LibraryReceiptHashParser.merge(existing: lhs, candidate: rhs)
            let mergedRL = LibraryReceiptHashParser.merge(existing: rhs, candidate: lhs)

            if t1 != t2 {
                XCTAssertEqual(mergedLR, t1 > t2 ? lhs : rhs)
                XCTAssertEqual(mergedRL, mergedLR)
            } else if e1 != e2 {
                XCTAssertEqual(mergedLR, e1 == .fileCommitted ? lhs : rhs)
                XCTAssertEqual(mergedRL, mergedLR)
            } else if s1 != s2 {
                XCTAssertEqual(mergedLR, s1 > s2 ? lhs : rhs)
                XCTAssertEqual(mergedRL, mergedLR)
            }
        }
    }

    func testFilmModeGuardSkipsWritablePhotosOnly() throws {
        let validHash = String(repeating: "0", count: 63) + "f"
        let startedAt = Date(timeIntervalSince1970: 1_750_000_000)
        let filmSession = LibraryReceiptHashParser.ReceiptSessionContext(
            sessionID: "sess-film",
            startedAt: startedAt,
            destinationPath: "/Volumes/Lib",
            dryRun: false,
            filmModeUsed: true
        )

        for ext in ["jpg", "JPG", "jpeg", "tif", "tiff", "heic", "png"] {
            let line = try jsonLine([
                "session_id": "sess-film",
                "event_type": "FILE_COMMITTED",
                "phase": "commit",
                "timestamp": "2026-07-01T10:00:00Z",
                "data": [
                    "executed": true,
                    "outcome": "committed",
                    "final_path": "/Volumes/Lib/1998/199807/cam/Photos/IMG.\(ext)",
                    "hash_sha256_source": validHash,
                ],
            ])
            XCTAssertNil(
                LibraryReceiptHashParser.parseFileHashEventLine(line, session: filmSession),
                "Expected Film Mode writable extension .\(ext) to be excluded"
            )
        }

        for ext in ["cr2", "arw", "dng", "mp4", "wav", "xmp"] {
            let line = try jsonLine([
                "session_id": "sess-film",
                "event_type": "FILE_COMMITTED",
                "phase": "commit",
                "timestamp": "2026-07-01T10:00:00Z",
                "data": [
                    "executed": true,
                    "outcome": "committed",
                    "final_path": "/Volumes/Lib/1998/199807/cam/Photos/IMG.\(ext)",
                    "hash_sha256_source": validHash,
                ],
            ])
            let parsed = LibraryReceiptHashParser.parseFileHashEventLine(line, session: filmSession)
            XCTAssertEqual(parsed?.hashSHA256, validHash, "Expected extension .\(ext) to remain eligible")
        }
    }

    func testEventFilteringIgnoresDryRunUncommittedMalformedAndInvalidHashes() throws {
        let validHashUpper = String(repeating: "A", count: 64)
        let validHashLower = String(repeating: "a", count: 64)
        let startedAt = Date(timeIntervalSince1970: 1_750_000_000)

        let drySession = LibraryReceiptHashParser.ReceiptSessionContext(
            sessionID: "sess-dry",
            startedAt: startedAt,
            destinationPath: "/dest",
            dryRun: true,
            filmModeUsed: false
        )
        let validCommitLine = try jsonLine([
            "session_id": "sess-1",
            "event_type": "FILE_COMMITTED",
            "phase": "commit",
            "timestamp": "2026-07-01T10:00:00Z",
            "data": [
                "executed": true,
                "outcome": "committed",
                "final_path": "/dest/2026/A.JPG",
                "hash_sha256_source": validHashUpper,
            ],
        ])
        XCTAssertNil(LibraryReceiptHashParser.parseFileHashEventLine(validCommitLine, session: drySession))

        let realSession = LibraryReceiptHashParser.ReceiptSessionContext(
            sessionID: "sess-1",
            startedAt: startedAt,
            destinationPath: "/dest",
            dryRun: false,
            filmModeUsed: false
        )
        let parsedCommit = LibraryReceiptHashParser.parseFileHashEventLine(validCommitLine, session: realSession)
        XCTAssertEqual(parsedCommit?.hashSHA256, validHashLower)
        XCTAssertEqual(parsedCommit?.sourceEventType, .fileCommitted)

        let dupLine = try jsonLine([
            "session_id": "sess-1",
            "event_type": "DUPLICATE_SKIPPED",
            "phase": "plan",
            "timestamp": "2026-07-01T10:01:00Z",
            "data": [
                "duplicate_of_path": "/dest/2026/A-1.JPG",
                "final_path": "/dest/2026/ignored.JPG",
                "hash_sha256_source": validHashUpper,
            ],
        ])
        let parsedDup = LibraryReceiptHashParser.parseFileHashEventLine(dupLine, session: realSession)
        XCTAssertEqual(parsedDup?.relativeLibraryPath, "2026/a-1.jpg")
        XCTAssertEqual(parsedDup?.sourceEventType, .duplicateSkipped)

        let badCommitLines = [
            try jsonLine([
                "event_type": "FILE_COMMITTED",
                "phase": "commit",
                "data": ["executed": false, "outcome": "committed", "final_path": "/dest/2026/A.JPG", "hash_sha256_source": validHashLower],
            ]),
            try jsonLine([
                "event_type": "FILE_COMMITTED",
                "phase": "plan",
                "data": ["executed": true, "outcome": "committed", "final_path": "/dest/2026/A.JPG", "hash_sha256_source": validHashLower],
            ]),
            try jsonLine([
                "event_type": "FILE_COMMITTED",
                "phase": "commit",
                "data": ["executed": true, "outcome": "duplicate_not_copied", "final_path": "/dest/2026/A.JPG", "hash_sha256_source": validHashLower],
            ]),
            try jsonLine([
                "event_type": "FILE_COMMITTED",
                "phase": "commit",
                "data": ["executed": true, "outcome": "committed", "final_path": "/dest/2026/A.JPG", "hash_sha256_source": "not-a-hash"],
            ]),
            Data("{malformed FILE_COMMITTED".utf8),
        ]
        for line in badCommitLines {
            XCTAssertNil(LibraryReceiptHashParser.parseFileHashEventLine(line, session: realSession))
        }
    }

    func testFinalSummaryRendererOmitsWhenEmptyAndIncludesHashChangedWarnings() throws {
        let renderer = FinalSummaryRenderer()
        let baseCounts = IngestCounts(
            candidates: 1,
            photos: 1,
            videos: 0,
            copied: 1,
            verified: 1,
            committed: 1,
            duplicateNotCopied: 0,
            conflictsRenamed: 1,
            errors: 0
        )
        let cleanResult = IngestSessionResult(
            sessionID: "sess-clean",
            finalStatus: "completed",
            dryRun: false,
            receiptPath: "/dest/_ingest_receipts/sess-clean.ndjson",
            receiptSink: "destination",
            stagingSessionPath: "/dest/_ingest_staging/sess-clean",
            pdfSummaryPath: nil,
            failurePhase: nil,
            failureReason: nil,
            firstErrors: [],
            phaseTimings: [],
            counts: baseCounts,
            idempotency: IngestIdempotency(classification: "new_files_committed", newFilesCommitted: 1, duplicatesSkipped: 0)
        )
        XCTAssertFalse(renderer.renderHuman(cleanResult, exitCode: 0).contains("Library integrity warning"))
        let cleanJSON = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(renderer.renderJSON(cleanResult, exitCode: 0).utf8)) as? [String: Any]
        )
        XCTAssertNil(cleanJSON["library_file_hash_changed_count"])
        XCTAssertNil(cleanJSON["library_file_hash_changed"])

        let warning = LibraryFileHashChangedWarning(
            relativeSourcePath: "DCIM/A.JPG",
            sourcePath: "/src/DCIM/A.JPG",
            finalPath: "/dest/2026/A.JPG",
            bytes: 4096,
            receiptHashSHA256: String(repeating: "a", count: 64),
            diskHashSHA256: String(repeating: "b", count: 64),
            receiptSessionID: "sess-prior"
        )
        let warnedResult = IngestSessionResult(
            sessionID: "sess-warned",
            finalStatus: "completed",
            dryRun: false,
            receiptPath: "/dest/_ingest_receipts/sess-warned.ndjson",
            receiptSink: "destination",
            stagingSessionPath: "/dest/_ingest_staging/sess-warned",
            pdfSummaryPath: nil,
            failurePhase: nil,
            failureReason: nil,
            firstErrors: [],
            phaseTimings: [],
            counts: baseCounts,
            idempotency: IngestIdempotency(classification: "new_files_committed", newFilesCommitted: 1, duplicatesSkipped: 0),
            libraryFileHashChangedWarnings: [warning]
        )
        XCTAssertTrue(
            renderer.renderHuman(warnedResult, exitCode: 0)
                .contains("Library integrity warning: 1 existing file(s) changed since prior receipt")
        )
        let warnedJSON = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(renderer.renderJSON(warnedResult, exitCode: 0).utf8)) as? [String: Any]
        )
        XCTAssertEqual(warnedJSON["library_file_hash_changed_count"] as? Int, 1)
        let entries = try XCTUnwrap(warnedJSON["library_file_hash_changed"] as? [[String: Any]])
        XCTAssertEqual(entries.first?["receipt_session_id"] as? String, "sess-prior")
        XCTAssertEqual(entries.first?["final_path"] as? String, "/dest/2026/A.JPG")
    }

    func testWarningReceiptPayloadSummaryCapAndFilmModeReceiptPayload() throws {
        let warning = LibraryFileHashChangedWarning(
            relativeSourcePath: "DCIM/A.JPG",
            sourcePath: "/src/DCIM/A.JPG",
            finalPath: "/dest/2026/A.JPG",
            bytes: 1234,
            receiptHashSHA256: String(repeating: "a", count: 64),
            diskHashSHA256: String(repeating: "b", count: 64),
            receiptSessionID: "sess-1"
        )
        let payload = warning.receiptPayload
        XCTAssertEqual(
            Set(payload.keys),
            [
                "path",
                "source_path",
                "final_path",
                "bytes",
                "hash_sha256_receipt",
                "hash_sha256_disk",
                "receipt_session_id",
                "message",
            ]
        )
        XCTAssertEqual(payload["bytes"] as? Int64, 1234)
        XCTAssertEqual(payload["receipt_session_id"] as? String, "sess-1")

        XCTAssertTrue(LibraryFileHashChangedWarning.summaryReceiptFields(for: []).isEmpty)
        let manyWarnings = Array(repeating: warning, count: 205)
        let summaryFields = LibraryFileHashChangedWarning.summaryReceiptFields(for: manyWarnings)
        XCTAssertEqual(summaryFields["library_file_hash_changed_count"] as? Int, 205)
        let cappedEntries = try XCTUnwrap(summaryFields["library_file_hash_changed"] as? [[String: Any]])
        XCTAssertEqual(cappedEntries.count, 200)

        let unusedPayload = FilmModeOverride.receiptPayload(for: nil, exifAppliedCount: 4, exifSkippedCount: 1)
        XCTAssertEqual(unusedPayload.keys.sorted(), ["used"])
        XCTAssertEqual(unusedPayload["used"] as? Bool, false)

        let fullOverride = FilmModeOverride(
            year: 1998,
            month: 7,
            camera: "Nikon FM2",
            lens: "50mm f/1.4",
            filmStock: "Portra 400",
            iso: 400,
            shotAtISO: 800,
            developmentNotes: "Push +1",
            scannerSetup: "Noritsu HS-1800",
            creator: "Alice",
            copyright: "(c) Alice"
        )
        let sessionStartedPayload = FilmModeOverride.receiptPayload(for: fullOverride)
        XCTAssertEqual(
            Set(sessionStartedPayload.keys),
            [
                "used", "year", "month", "camera",
                "film_stock", "iso", "lens", "shot_at_iso",
                "development_notes", "scanner", "creator", "copyright",
            ]
        )
        XCTAssertNil(sessionStartedPayload["exif_applied_count"])
        XCTAssertNil(sessionStartedPayload["exif_skipped_count"])

        let summaryPayload = FilmModeOverride.receiptPayload(for: fullOverride, exifAppliedCount: 12, exifSkippedCount: 3)
        XCTAssertEqual(summaryPayload["exif_applied_count"] as? Int, 12)
        XCTAssertEqual(summaryPayload["exif_skipped_count"] as? Int, 3)
        XCTAssertEqual(summaryPayload["scanner"] as? String, "Noritsu HS-1800")
    }

    private func jsonLine(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }
}
