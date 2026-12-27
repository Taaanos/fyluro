import Foundation
import XCTest
@testable import FyluroCore

private struct TestSeededRNG {
    private var state: UInt64

    init(seed: UInt64) {
        self.state = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed
    }

    mutating func nextUInt64() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func nextInt(upperBound: Int) -> Int {
        Int(nextUInt64() % UInt64(upperBound))
    }
}

final class ArchivePathSchemeEvidenceTests: XCTestCase {
    func testAllV1SchemesRoundTripAndCLIFlagsReconstructWithFixedSeed() throws {
        XCTAssertEqual(ImportPathScheme.allV1Schemes.count, 12)

        var rng = TestSeededRNG(seed: 0x5724_0001)
        for _ in 0..<64 {
            let scheme = ImportPathScheme.allV1Schemes[rng.nextInt(upperBound: ImportPathScheme.allV1Schemes.count)]
            let raw = scheme.receiptPathSchemeString
            let parsed = ImportPathScheme.parseReceiptPathSchemeString(raw)
            XCTAssertEqual(parsed, scheme)
            XCTAssertEqual(ImportPathScheme.parseReceiptPathSchemeString("  \(raw)\n"), scheme)
            XCTAssertFalse(scheme.displayLabel.isEmpty)

            let reconstructed = reconstructFromCLIFlags(try XCTUnwrap(scheme.cliMatchingArguments))
            XCTAssertEqual(reconstructed, scheme)
        }

        XCTAssertNil(ImportPathScheme.parseReceiptPathSchemeString(""))
        XCTAssertNil(ImportPathScheme.parseReceiptPathSchemeString("{YYYY}/{MM}/{camera}/{filename}"))
    }

    func testParserHeaderRejectsInvalidOrMissingFields() {
        let valid = makeEventLine(
            eventType: "SESSION_STARTED",
            timestamp: "2026-12-26T08:00:00Z",
            data: [
                "path_scheme": ImportPathScheme.default.receiptPathSchemeString,
                "dry_run": false,
            ]
        )
        guard case .parsed(let header) = ReceiptPathSchemeParser.parseHeaderLine(valid) else {
            XCTFail("Expected parsed header")
            return
        }
        XCTAssertEqual(header.pathSchemeString, ImportPathScheme.default.receiptPathSchemeString)
        XCTAssertFalse(header.dryRun)

        // Numeric 0 is not a JSON boolean.
        let numericDryRun = makeEventLine(
            eventType: "SESSION_STARTED",
            timestamp: "2026-12-26T08:00:00Z",
            data: [
                "path_scheme": ImportPathScheme.default.receiptPathSchemeString,
                "dry_run": 0,
            ]
        )
        if case .parsed = ReceiptPathSchemeParser.parseHeaderLine(numericDryRun) {
            XCTFail("Expected unreadable for numeric dry_run")
        }

        let wrongEvent = makeEventLine(
            eventType: "SCAN_SUMMARY",
            timestamp: "2026-12-26T08:00:00Z",
            data: [
                "path_scheme": ImportPathScheme.default.receiptPathSchemeString,
                "dry_run": false,
            ]
        )
        if case .parsed = ReceiptPathSchemeParser.parseHeaderLine(wrongEvent) {
            XCTFail("Expected unreadable for non-SESSION_STARTED event")
        }

        if case .parsed = ReceiptPathSchemeParser.parseHeaderLine(Data("{not-json".utf8)) {
            XCTFail("Expected unreadable for corrupt JSON")
        }
    }

    func testParserBodyLibraryImpactRules() {
        let scheme = ImportPathScheme.default.receiptPathSchemeString

        // Completed with committed > 0 qualifies.
        let committedData = joinLines([
            makeEventLine(eventType: "SESSION_STARTED", data: ["path_scheme": scheme, "dry_run": false]),
            makeEventLine(eventType: "SUMMARY", data: ["totals_by_outcome": ["committed": 2, "duplicate_not_copied": 0]]),
            makeEventLine(eventType: "SESSION_FINISHED", data: ["status": "completed"]),
        ])
        XCTAssertEqual(
            ReceiptPathSchemeParser.parseReceiptBody(committedData),
            .parsed(ReceiptBodyImpact(qualifiesAsLibraryEvidence: true, crashedWithCommit: false))
        )

        // Dry run does not qualify even if summary has numbers.
        let dryRunData = joinLines([
            makeEventLine(eventType: "SESSION_STARTED", data: ["path_scheme": scheme, "dry_run": true]),
            makeEventLine(eventType: "SUMMARY", data: ["totals_by_outcome": ["committed": 0, "duplicate_not_copied": 3]]),
            makeEventLine(eventType: "SESSION_FINISHED", data: ["status": "completed"]),
        ])
        XCTAssertEqual(
            ReceiptPathSchemeParser.parseReceiptBody(dryRunData),
            .parsed(ReceiptBodyImpact(qualifiesAsLibraryEvidence: false, crashedWithCommit: false))
        )

        // Aborted with committed > 0 qualifies (I-7).
        let abortedWithCommit = joinLines([
            makeEventLine(eventType: "SESSION_STARTED", data: ["path_scheme": scheme, "dry_run": false]),
            makeEventLine(eventType: "FILE_COMMITTED", phase: "commit", data: ["executed": true]),
            makeEventLine(eventType: "SUMMARY", data: ["status": "aborted", "totals_by_outcome": ["committed": 1, "duplicate_not_copied": 0]]),
            makeEventLine(eventType: "SESSION_FINISHED", data: ["status": "aborted"]),
        ])
        XCTAssertEqual(
            ReceiptPathSchemeParser.parseReceiptBody(abortedWithCommit),
            .parsed(ReceiptBodyImpact(qualifiesAsLibraryEvidence: true, crashedWithCommit: false))
        )

        // Aborted with committed == 0 and duplicate_not_copied > 0 does not qualify.
        let abortedDuplicatesOnly = joinLines([
            makeEventLine(eventType: "SESSION_STARTED", data: ["path_scheme": scheme, "dry_run": false]),
            makeEventLine(eventType: "SUMMARY", data: ["status": "aborted", "totals_by_outcome": ["committed": 0, "duplicate_not_copied": 3]]),
            makeEventLine(eventType: "SESSION_FINISHED", data: ["status": "aborted"]),
        ])
        XCTAssertEqual(
            ReceiptPathSchemeParser.parseReceiptBody(abortedDuplicatesOnly),
            .parsed(ReceiptBodyImpact(qualifiesAsLibraryEvidence: false, crashedWithCommit: false))
        )

        // Aborted with committed > 0 and duplicate_not_copied > 0 qualifies (I-7).
        let abortedWithCommitAndDuplicates = joinLines([
            makeEventLine(eventType: "SESSION_STARTED", data: ["path_scheme": scheme, "dry_run": false]),
            makeEventLine(eventType: "SUMMARY", data: ["status": "aborted", "totals_by_outcome": ["committed": 1, "duplicate_not_copied": 2]]),
            makeEventLine(eventType: "SESSION_FINISHED", data: ["status": "aborted"]),
        ])
        XCTAssertEqual(
            ReceiptPathSchemeParser.parseReceiptBody(abortedWithCommitAndDuplicates),
            .parsed(ReceiptBodyImpact(qualifiesAsLibraryEvidence: true, crashedWithCommit: false))
        )

        // Aborted with zero committed and zero duplicates does not qualify.
        let abortedEmpty = joinLines([
            makeEventLine(eventType: "SESSION_STARTED", data: ["path_scheme": scheme, "dry_run": false]),
            makeEventLine(eventType: "SUMMARY", data: ["status": "aborted", "totals_by_outcome": ["committed": 0, "duplicate_not_copied": 0]]),
            makeEventLine(eventType: "SESSION_FINISHED", data: ["status": "aborted"]),
        ])
        XCTAssertEqual(
            ReceiptPathSchemeParser.parseReceiptBody(abortedEmpty),
            .parsed(ReceiptBodyImpact(qualifiesAsLibraryEvidence: false, crashedWithCommit: false))
        )

        // Idempotent rerun qualifies.
        let rerunData = joinLines([
            makeEventLine(eventType: "SESSION_STARTED", data: ["path_scheme": scheme, "dry_run": false]),
            makeEventLine(eventType: "SUMMARY", data: ["status": "completed", "totals_by_outcome": ["committed": 0, "duplicate_not_copied": 5]]),
            makeEventLine(eventType: "SESSION_FINISHED", data: ["status": "completed"]),
        ])
        XCTAssertEqual(
            ReceiptPathSchemeParser.parseReceiptBody(rerunData),
            .parsed(ReceiptBodyImpact(qualifiesAsLibraryEvidence: true, crashedWithCommit: false))
        )

        // Crashed with executed commit-phase FILE_COMMITTED and truncated trailing line qualifies.
        let crashedWithCommit = joinLines([
            makeEventLine(eventType: "SESSION_STARTED", data: ["path_scheme": scheme, "dry_run": false]),
            makeEventLine(eventType: "FILE_COMMITTED", phase: "commit", data: ["executed": true]),
            Data("{\"event_type\":\"FILE_COMMIT".utf8),
        ])
        XCTAssertEqual(
            ReceiptPathSchemeParser.parseReceiptBody(crashedWithCommit),
            .parsed(ReceiptBodyImpact(qualifiesAsLibraryEvidence: true, crashedWithCommit: true))
        )

        // Crashed with executed commit-phase FILE_COMMIT_STARTED qualifies.
        let crashedCommitStarted = joinLines([
            makeEventLine(eventType: "SESSION_STARTED", data: ["path_scheme": scheme, "dry_run": false]),
            makeEventLine(eventType: "FILE_COMMIT_STARTED", phase: "commit", data: ["executed": true]),
        ])
        XCTAssertEqual(
            ReceiptPathSchemeParser.parseReceiptBody(crashedCommitStarted),
            .parsed(ReceiptBodyImpact(qualifiesAsLibraryEvidence: true, crashedWithCommit: true))
        )

        // Crashed with plan-time or non-executed commit events does not qualify (ADR-012).
        let crashedPlanTimeCommit = joinLines([
            makeEventLine(eventType: "SESSION_STARTED", data: ["path_scheme": scheme, "dry_run": false]),
            makeEventLine(eventType: "FILE_COMMITTED", phase: "plan", data: ["executed": false]),
        ])
        XCTAssertEqual(
            ReceiptPathSchemeParser.parseReceiptBody(crashedPlanTimeCommit),
            .parsed(ReceiptBodyImpact(qualifiesAsLibraryEvidence: false, crashedWithCommit: false))
        )

        let crashedCommitNotExecuted = joinLines([
            makeEventLine(eventType: "SESSION_STARTED", data: ["path_scheme": scheme, "dry_run": false]),
            makeEventLine(eventType: "FILE_COMMITTED", phase: "commit", data: ["executed": false]),
            makeEventLine(eventType: "FILE_COMMIT_STARTED", phase: "commit", data: [:]),
        ])
        XCTAssertEqual(
            ReceiptPathSchemeParser.parseReceiptBody(crashedCommitNotExecuted),
            .parsed(ReceiptBodyImpact(qualifiesAsLibraryEvidence: false, crashedWithCommit: false))
        )

        let crashedPlanPhaseExecutedTrue = joinLines([
            makeEventLine(eventType: "SESSION_STARTED", data: ["path_scheme": scheme, "dry_run": false]),
            makeEventLine(eventType: "FILE_COMMITTED", phase: "plan", data: ["executed": true]),
        ])
        XCTAssertEqual(
            ReceiptPathSchemeParser.parseReceiptBody(crashedPlanPhaseExecutedTrue),
            .parsed(ReceiptBodyImpact(qualifiesAsLibraryEvidence: false, crashedWithCommit: false))
        )

        // Crashed before commit does not qualify.
        let crashedBeforeCommit = joinLines([
            makeEventLine(eventType: "SESSION_STARTED", data: ["path_scheme": scheme, "dry_run": false]),
            makeEventLine(eventType: "FILE_COPIED", data: [:]),
        ])
        XCTAssertEqual(
            ReceiptPathSchemeParser.parseReceiptBody(crashedBeforeCommit),
            .parsed(ReceiptBodyImpact(qualifiesAsLibraryEvidence: false, crashedWithCommit: false))
        )

        // Corrupt non-final line returns unreadable.
        let corruptMiddleLine = joinLines([
            makeEventLine(eventType: "SESSION_STARTED", data: ["path_scheme": scheme, "dry_run": false]),
            Data("{corrupt-middle".utf8),
            makeEventLine(eventType: "SESSION_FINISHED", data: ["status": "completed"]),
        ])
        if case .parsed = ReceiptPathSchemeParser.parseReceiptBody(corruptMiddleLine) {
            XCTFail("Expected unreadable for corrupt middle line")
        }
    }

    func testEvaluatorDecisionMatrix() {
        let schemeA = ImportPathScheme.default
        let schemeB = ImportPathScheme(
            chronologicalLayout: .yearMonthNested,
            includeCameraFolder: false,
            splitPhotoCompression: true
        )
        let now = Date(timeIntervalSince1970: 1_766_736_000)

        for dryRun in [false, true] {
            for allowChange in [false, true] {
                XCTAssertEqual(
                    ArchivePathSchemeEvaluator.evaluate(
                        resolution: .noEvidence,
                        chosenScheme: schemeB,
                        dryRun: dryRun,
                        allowSchemeChange: allowChange
                    ),
                    .allow
                )

                XCTAssertEqual(
                    ArchivePathSchemeEvaluator.evaluate(
                        resolution: .detected(
                            schemeString: schemeA.receiptPathSchemeString,
                            parsedScheme: schemeA,
                            sessionID: "s1",
                            recordedAt: now,
                            historyContainsMultipleSchemes: false
                        ),
                        chosenScheme: schemeA,
                        dryRun: dryRun,
                        allowSchemeChange: allowChange
                    ),
                    .allow
                )
            }
        }

        let mismatchResolution = ArchivePathSchemeResolution.detected(
            schemeString: schemeA.receiptPathSchemeString,
            parsedScheme: schemeA,
            sessionID: "s1",
            recordedAt: now,
            historyContainsMultipleSchemes: true
        )
        XCTAssertEqual(
            ArchivePathSchemeEvaluator.evaluate(resolution: mismatchResolution, chosenScheme: schemeB, dryRun: false, allowSchemeChange: false),
            .blockMismatch(
                archiveScheme: schemeA.receiptPathSchemeString,
                parsedArchiveScheme: schemeA,
                chosenScheme: schemeB.receiptPathSchemeString,
                historyContainsMultipleSchemes: true
            )
        )
        XCTAssertEqual(
            ArchivePathSchemeEvaluator.evaluate(resolution: mismatchResolution, chosenScheme: schemeB, dryRun: false, allowSchemeChange: true),
            .allowWithOverride(
                archiveScheme: schemeA.receiptPathSchemeString,
                chosenScheme: schemeB.receiptPathSchemeString
            )
        )
        XCTAssertEqual(
            ArchivePathSchemeEvaluator.evaluate(resolution: mismatchResolution, chosenScheme: schemeB, dryRun: true, allowSchemeChange: false),
            .allowDryRunWithMismatchWarning(
                archiveScheme: schemeA.receiptPathSchemeString,
                parsedArchiveScheme: schemeA,
                chosenScheme: schemeB.receiptPathSchemeString,
                historyContainsMultipleSchemes: true
            )
        )

        let unreadable = ArchivePathSchemeResolution.unreadableReceipts(unreadableFiles: ["bad.ndjson"])
        XCTAssertEqual(
            ArchivePathSchemeEvaluator.evaluate(resolution: unreadable, chosenScheme: schemeB, dryRun: false, allowSchemeChange: false),
            .blockUnreadableReceipts(unreadableFiles: ["bad.ndjson"])
        )
        XCTAssertEqual(
            ArchivePathSchemeEvaluator.evaluate(resolution: unreadable, chosenScheme: schemeB, dryRun: false, allowSchemeChange: true),
            .allowWithUnreadableOverride(unreadableFiles: ["bad.ndjson"])
        )
        XCTAssertEqual(
            ArchivePathSchemeEvaluator.evaluate(resolution: unreadable, chosenScheme: schemeB, dryRun: true, allowSchemeChange: false),
            .allowDryRunWithUnreadableWarning(unreadableFiles: ["bad.ndjson"])
        )
    }

    func testStructuralEqualityBetweenLegacyV1AndCanonicalTokenStrings() throws {
        for v1Scheme in ImportPathScheme.allV1Schemes {
            let legacy = v1Scheme.receiptPathSchemeString
            let canonical = "\(v1Scheme.template.canonicalString)/<filename> ; \(v1Scheme.template.unsortedCanonicalString)/<filename>"
            XCTAssertTrue(ImportPathScheme.schemesMatch(legacy, canonical))

            let resolution = ArchivePathSchemeResolution.detected(
                schemeString: legacy,
                parsedScheme: nil,
                sessionID: "s1",
                recordedAt: Date(timeIntervalSince1970: 1_700_000_000),
                historyContainsMultipleSchemes: false
            )
            XCTAssertEqual(
                ArchivePathSchemeEvaluator.evaluate(
                    resolution: resolution,
                    chosenScheme: ImportPathScheme(template: try FolderTemplate(canonicalString: v1Scheme.template.canonicalString)),
                    dryRun: false,
                    allowSchemeChange: false
                ),
                .allow
            )
        }
    }

    func testCustomTemplateReceiptParsingAndUnknownFutureFallback() throws {
        let customTemplate = try FolderTemplate(canonicalString: "{YYYY}/{YYYY}-{MM}-{DD}/{camera_model}/{media_type}_{raw_split}")
        let customScheme = ImportPathScheme(template: customTemplate)
        XCTAssertNil(customScheme.cliMatchingArguments)
        XCTAssertTrue(customScheme.usesCustomTemplate)

        let receiptString = customScheme.receiptPathSchemeString
        XCTAssertEqual(
            receiptString,
            "{YYYY}/{YYYY}-{MM}-{DD}/{camera_model}/{media_type}_{raw_split}/<filename> ; _unsorted/{camera_model}/{media_type}_{raw_split}/<filename>"
        )
        XCTAssertEqual(ImportPathScheme.parseReceiptPathSchemeString(receiptString), customScheme)

        // Tampered unsorted half must not parse as a valid FolderTemplate.
        let tampered = "{YYYY}/{YYYY}-{MM}-{DD}/{camera_model}/<filename> ; _unsorted/<filename>"
        XCTAssertNil(ImportPathScheme.parseReceiptPathSchemeString(tampered))

        // Unknown future format falls back to raw string equality.
        let futureFormat = "{future_token}/{YYYY}/<filename> ; _unsorted/<filename>"
        XCTAssertNil(ImportPathScheme.parseReceiptPathSchemeString(futureFormat))
        XCTAssertTrue(ImportPathScheme.schemesMatch(futureFormat, futureFormat))
        XCTAssertFalse(ImportPathScheme.schemesMatch(futureFormat, receiptString))

        let futureResolution = ArchivePathSchemeResolution.detected(
            schemeString: futureFormat,
            parsedScheme: nil,
            sessionID: "future-1",
            recordedAt: Date(timeIntervalSince1970: 1_700_000_000),
            historyContainsMultipleSchemes: false
        )
        XCTAssertEqual(
            ArchivePathSchemeEvaluator.evaluate(
                resolution: futureResolution,
                chosenScheme: customScheme,
                dryRun: false,
                allowSchemeChange: false
            ),
            .blockMismatch(
                archiveScheme: futureFormat,
                parsedArchiveScheme: nil,
                chosenScheme: receiptString,
                historyContainsMultipleSchemes: false
            )
        )
    }

    private func reconstructFromCLIFlags(_ args: [String]) -> ImportPathScheme {
        var layout: PathChronologicalLayout = .yearYearMonthCompact
        var includeCamera = true
        var splitRaw = false
        var index = 0
        while index < args.count {
            let arg = args[index]
            if arg == "--path-chronological", index + 1 < args.count {
                layout = PathChronologicalLayout.parseCLIValue(args[index + 1]) ?? .yearYearMonthCompact
                index += 2
                continue
            }
            if arg == "--path-no-camera" {
                includeCamera = false
            } else if arg == "--path-split-raw" {
                splitRaw = true
            }
            index += 1
        }
        return ImportPathScheme(
            chronologicalLayout: layout,
            includeCameraFolder: includeCamera,
            splitPhotoCompression: splitRaw
        )
    }

    private func makeEventLine(
        eventType: String,
        phase: String = "scan",
        timestamp: String = "2026-12-26T08:00:00Z",
        data: [String: Any]
    ) -> Data {
        let payload: [String: Any] = [
            "session_id": "test-session",
            "event_index": 1,
            "timestamp": timestamp,
            "event_type": eventType,
            "phase": phase,
            "data": data,
        ]
        return try! JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
    }

    private func joinLines(_ lines: [Data]) -> Data {
        var output = Data()
        for line in lines {
            output.append(line)
            output.append(0x0A)
        }
        return output
    }
}
