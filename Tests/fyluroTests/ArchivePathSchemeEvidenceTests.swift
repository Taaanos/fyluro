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

        // Unknown future format falls back to trimmed raw string equality via ImportPathScheme.schemesMatch.
        let futureFormat = "{future_token}/{YYYY}/<filename> ; _unsorted/<filename>"
        XCTAssertNil(ImportPathScheme.parseReceiptPathSchemeString(futureFormat))
        XCTAssertTrue(ImportPathScheme.schemesMatch(futureFormat, futureFormat))
        XCTAssertTrue(ImportPathScheme.schemesMatch("  \(futureFormat)\n", futureFormat))
        XCTAssertFalse(ImportPathScheme.schemesMatch(futureFormat, receiptString))

        let paddedFutureScheme = ImportPathScheme(
            template: try FolderTemplate(canonicalString: "{YYYY}/{MM}")
        )
        let matchingRawResolution = ArchivePathSchemeResolution.detected(
            schemeString: "  \(paddedFutureScheme.receiptPathSchemeString)\n",
            parsedScheme: nil,
            sessionID: "future-match",
            recordedAt: Date(timeIntervalSince1970: 1_700_000_000),
            historyContainsMultipleSchemes: false
        )
        XCTAssertEqual(
            ArchivePathSchemeEvaluator.evaluate(
                resolution: matchingRawResolution,
                chosenScheme: paddedFutureScheme,
                dryRun: false,
                allowSchemeChange: false
            ),
            .allow
        )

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

    func testStreamParserMatchesJSONReferenceAndChunkSizesWithFixedSeed() {
        let scheme = ImportPathScheme.default.receiptPathSchemeString
        let header = makeEventLine(
            eventType: "SESSION_STARTED",
            timestamp: "2026-12-26T08:00:00Z",
            data: ["path_scheme": scheme, "dry_run": false]
        )

        var explicitCases: [Data] = [
            // Duplicate keys are tested separately below because JSONSerialization keeps the first value
            // while RFC 8259 streaming keeps the last value.
            // Out-of-order keys (data before event_type and phase).
            joinLines([
                header,
                Data(#"{"data":{"totals_by_outcome":{"duplicate_not_copied":0,"committed":2},"status":"completed"},"phase":"finalize","event_type":"SUMMARY"}"#.utf8),
                Data(#"{"data":{"status":"completed"},"event_type":"SESSION_FINISHED"}"#.utf8),
            ]),
            // Unicode escapes in keys and values, plus surrogate pairs and multi-byte UTF-8.
            joinLines([
                header,
                Data(#"{"\u0065vent_type":"FILE_\u0043OMMITTED","ph\u0061se":"commit","note":"café \uD83D\uDCF7 \u00E9","data":{"ex\u0065cuted":true}}"#.utf8),
            ]),
            // Nested decoy keys inside extra objects must not leak into outer scopes.
            joinLines([
                header,
                Data(#"{"event_type":"FILE_COMMITTED","phase":"commit","data":{"extra":{"executed":true},"executed":false}}"#.utf8),
                Data(#"{"event_type":"SUMMARY","data":{"status":"aborted","totals_by_outcome":{"nested":{"committed":99},"committed":0,"duplicate_not_copied":3}}}"#.utf8),
                Data(#"{"event_type":"SESSION_FINISHED","data":{"status":"aborted"}}"#.utf8),
            ]),
            // Numeric executed (not bool) and boolean committed (not int) must be ignored.
            joinLines([
                header,
                Data(#"{"event_type":"FILE_COMMITTED","phase":"commit","data":{"executed":1}}"#.utf8),
                Data(#"{"event_type":"SUMMARY","data":{"status":"completed","totals_by_outcome":{"committed":true,"duplicate_not_copied":false}}}"#.utf8),
                Data(#"{"event_type":"SESSION_FINISHED","data":{"status":"completed"}}"#.utf8),
            ]),
            // Fractional and exponent numbers in totals_by_outcome match NSNumber.intValue.
            joinLines([
                header,
                Data(#"{"event_type":"SUMMARY","data":{"status":"completed","totals_by_outcome":{"committed":1.9,"duplicate_not_copied":1e1}}}"#.utf8),
                Data(#"{"event_type":"SESSION_FINISHED","data":{"status":"completed"}}"#.utf8),
            ]),
            // Non-object totals_by_outcome leaves sawSummary false; subsequent valid SUMMARY wins.
            joinLines([
                header,
                Data(#"{"event_type":"SUMMARY","data":{"status":"completed","totals_by_outcome":null}}"#.utf8),
                Data(#"{"event_type":"SUMMARY","data":{"status":"completed","totals_by_outcome":{"committed":2,"duplicate_not_copied":0}}}"#.utf8),
            ]),
            // CRLF line endings, blank lines, and trailing truncated line.
            Data(String(decoding: header, as: UTF8.self).appending("\r\n\r\n{\"event_type\":\"FILE_COMMITTED\",\"phase\":\"commit\",\"data\":{\"executed\":true}}\r\n\r\n{\"trunc").utf8),
            // Corrupt line after SESSION_FINISHED must be unreadable even as final line.
            joinLines([
                header,
                Data(#"{"event_type":"SESSION_FINISHED","data":{"status":"completed"}}"#.utf8),
                Data(#"{"trunc"#.utf8),
            ]),
            // Missing event_type before SESSION_FINISHED as last line is treated as truncated tail.
            joinLines([
                header,
                Data(#"{"event_type":"FILE_COMMITTED","phase":"commit","data":{"executed":true}}"#.utf8),
                Data(#"{"phase":"commit"}"#.utf8),
            ]),
            // Missing event_type followed by another non-empty line is unreadable.
            joinLines([
                header,
                Data(#"{"phase":"commit"}"#.utf8),
                Data(#"{"event_type":"FILE_COPIED","phase":"copy","data":{}}"#.utf8),
            ]),
        ]

        // Generate 200 deterministic synthetic receipts.
        var rng = TestSeededRNG(seed: 0x0101_2026)
        let eventTypes = ["SCAN_PROGRESS", "FILE_COPIED", "FILE_COMMIT_STARTED", "FILE_COMMITTED", "SUMMARY", "SESSION_FINISHED"]
        let phases = ["scan", "copy", "commit", "finalize"]
        let statuses = ["completed", "aborted", "other"]

        for _ in 0..<200 {
            let dryRun = rng.nextInt(upperBound: 4) == 0
            var lines: [Data] = [
                makeEventLine(
                    eventType: "SESSION_STARTED",
                    timestamp: "2026-12-26T08:00:00Z",
                    data: ["path_scheme": scheme, "dry_run": dryRun]
                ),
            ]
            let bodyCount = rng.nextInt(upperBound: 8)
            for _ in 0..<bodyCount {
                let kind = rng.nextInt(upperBound: 14)
                if kind == 0 {
                    lines.append(Data())
                    continue
                }
                if kind == 1 {
                    lines.append(Data("{bad-json".utf8))
                    continue
                }
                if kind == 2 {
                    lines.append(Data(#"{"phase":"copy","data":{}}"#.utf8))
                    continue
                }
                let eventType = eventTypes[rng.nextInt(upperBound: eventTypes.count)]
                let phase = phases[rng.nextInt(upperBound: phases.count)]
                var data: [String: Any] = ["note": "café-\(rng.nextInt(upperBound: 999))"]
                if eventType == "FILE_COMMITTED" || eventType == "FILE_COMMIT_STARTED" {
                    switch rng.nextInt(upperBound: 4) {
                    case 0: data["executed"] = true
                    case 1: data["executed"] = false
                    case 2: data["executed"] = 1
                    default: break
                    }
                } else if eventType == "SUMMARY" {
                    if rng.nextInt(upperBound: 5) != 0 {
                        data["status"] = statuses[rng.nextInt(upperBound: statuses.count)]
                    }
                    if rng.nextInt(upperBound: 6) != 0 {
                        let committedVal: Any = (rng.nextInt(upperBound: 5) == 0) ? true : rng.nextInt(upperBound: 4)
                        let dupVal: Any = (rng.nextInt(upperBound: 5) == 0) ? false : rng.nextInt(upperBound: 4)
                        data["totals_by_outcome"] = [
                            "committed": committedVal,
                            "duplicate_not_copied": dupVal,
                        ]
                    }
                } else if eventType == "SESSION_FINISHED" {
                    if rng.nextInt(upperBound: 4) != 0 {
                        data["status"] = statuses[rng.nextInt(upperBound: statuses.count)]
                    }
                }
                lines.append(makeEventLine(eventType: eventType, phase: phase, data: data))
            }

            var data = Data()
            let separator = rng.nextInt(upperBound: 2) == 0 ? Data("\n".utf8) : Data("\r\n".utf8)
            for (idx, line) in lines.enumerated() {
                data.append(line)
                if idx < lines.count - 1 || rng.nextInt(upperBound: 3) != 0 {
                    data.append(separator)
                }
            }
            explicitCases.append(data)
        }

        let chunkSizes = [0, 1, 7, 64]
        for (caseIndex, receiptData) in explicitCases.enumerated() {
            let expected = referenceParseReceiptBody(receiptData)
            for chunkSize in chunkSizes {
                let actual = parseWithStreamChunks(receiptData, chunkSize: chunkSize)
                XCTAssertEqual(
                    actual,
                    expected,
                    "Mismatch in case \(caseIndex) with chunkSize=\(chunkSize)"
                )
            }
        }

        // Duplicate keys follow last-wins semantics across all chunk sizes.
        let duplicateKeysReceipt = joinLines([
            header,
            Data(#"{"event_type":"FILE_COMMITTED","phase":"commit","data":{"executed":true},"phase":"plan"}"#.utf8),
            Data(#"{"event_type":"FILE_COMMITTED","phase":"commit","data":{"executed":true},"data":{}}"#.utf8),
            Data(#"{"event_type":"SUMMARY","data":{"totals_by_outcome":{"committed":4},"status":"completed"},"data":{"totals_by_outcome":{"committed":0},"status":"aborted"}}"#.utf8),
            Data(#"{"event_type":"SESSION_FINISHED","data":{"status":"aborted"}}"#.utf8),
        ])
        for chunkSize in chunkSizes {
            XCTAssertEqual(
                parseWithStreamChunks(duplicateKeysReceipt, chunkSize: chunkSize),
                .parsed(ReceiptBodyImpact(qualifiesAsLibraryEvidence: false, crashedWithCommit: false)),
                "Duplicate-key mismatch with chunkSize=\(chunkSize)"
            )
        }
    }

    func testStreamParserHandlesOversizedLinesAndStrictJSONRejection() {
        let scheme = ImportPathScheme.default.receiptPathSchemeString
        let header = makeEventLine(
            eventType: "SESSION_STARTED",
            timestamp: "2026-12-26T08:00:00Z",
            data: ["path_scheme": scheme, "dry_run": false]
        )

        // Multi-MiB PLAN_COMPUTED and SUMMARY lines fed in 64 KiB chunks.
        let bigPadding = String(repeating: "a", count: 2 * 1_024 * 1_024 + 123)
        let bigPlan = Data(#"{"event_type":"PLAN_COMPUTED","phase":"plan","data":{"blob":""#.utf8)
            + Data(bigPadding.utf8)
            + Data(#""}}"#.utf8)
        let bigSummary = Data(#"{"event_type":"SUMMARY","phase":"finalize","data":{"blob":""#.utf8)
            + Data(bigPadding.utf8)
            + Data(#"","status":"completed","totals_by_outcome":{"committed":1,"duplicate_not_copied":0}}}"#.utf8)
        let finished = Data(#"{"event_type":"SESSION_FINISHED","phase":"finalize","data":{"status":"completed"}}"#.utf8)
        let largeReceipt = joinLines([header, bigPlan, bigSummary, finished])

        XCTAssertEqual(
            parseWithStreamChunks(largeReceipt, chunkSize: 65_536),
            .parsed(ReceiptBodyImpact(qualifiesAsLibraryEvidence: true, crashedWithCommit: false))
        )

        let invalidMiddleLines: [Data] = [
            Data(#"{"event_type":"X","n":01}"#.utf8),
            Data(#"{"event_type":"X","n":1.}"#.utf8),
            Data(#"{"event_type":"X","n":1e}"#.utf8),
            Data(#"{"event_type":"X","n":-}"#.utf8),
            Data(#"{"event_type":"X","s":"\x41"}"#.utf8),
            Data(#"{"event_type":"X","s":"\uD800"}"#.utf8),
            Data(#"{"event_type":"X","s":"\uDC00"}"#.utf8),
            Data(#"{"event_type":"X","s":"\uD800x"}"#.utf8),
            Data(#"{"event_type":"X","s":""#.utf8) + Data([0xFF]) + Data(#""}"#.utf8),
            Data(#"{"event_type":"X","s":""#.utf8) + Data([0xC0, 0x80]) + Data(#""}"#.utf8),
            Data(#"{"event_type":"X","s":""#.utf8) + Data([0xE2, 0x82]) + Data(#""}"#.utf8),
            Data(#"{"event_type":"X","s":"a"#.utf8) + Data([0x07]) + Data(#"b"}"#.utf8),
            Data(#"{"event_type":"X",}"#.utf8),
            Data(#"{"event_type":"X","a":[1,]}"#.utf8),
            Data(#"{"event_type":"X"} trailing"#.utf8),
            Data("   ".utf8),
            Data("[]".utf8),
        ]

        for (index, badLine) in invalidMiddleLines.enumerated() {
            let receipt = joinLines([header, badLine, finished])
            let result = parseWithStreamChunks(receipt, chunkSize: 7)
            if case .parsed = result {
                XCTFail("Expected unreadable for invalid middle line \(index): \(String(decoding: badLine, as: UTF8.self))")
            }
        }
    }

    private func parseWithStreamChunks(_ data: Data, chunkSize: Int) -> ReceiptBodyParseResult {
        var parser = ReceiptBodyStreamParser()
        if chunkSize == 0 {
            _ = parser.feed(data)
            return parser.finish()
        }
        var offset = data.startIndex
        while offset < data.endIndex {
            let end = min(offset + chunkSize, data.endIndex)
            let keepGoing = parser.feed(data[offset..<end])
            if !keepGoing {
                break
            }
            offset = end
        }
        return parser.finish()
    }

    private func referenceParseReceiptBody(_ receiptData: Data) -> ReceiptBodyParseResult {
        var lines: [Data] = []
        var lineStart = receiptData.startIndex
        var cursor = receiptData.startIndex

        func trimTrailing(_ slice: Data) -> Data {
            var end = slice.endIndex
            while end > slice.startIndex {
                let prev = slice.index(before: end)
                if slice[prev] == 0x0A || slice[prev] == 0x0D {
                    end = prev
                } else {
                    break
                }
            }
            return slice[slice.startIndex..<end]
        }

        while cursor < receiptData.endIndex {
            if receiptData[cursor] == 0x0A {
                let slice = trimTrailing(receiptData[lineStart..<cursor])
                if !slice.isEmpty {
                    lines.append(Data(slice))
                }
                lineStart = receiptData.index(after: cursor)
            }
            cursor = receiptData.index(after: cursor)
        }
        if lineStart < receiptData.endIndex {
            let tail = trimTrailing(receiptData[lineStart..<receiptData.endIndex])
            if !tail.isEmpty {
                lines.append(Data(tail))
            }
        }

        guard let firstLine = lines.first else {
            return .unreadable(reason: "empty receipt")
        }
        let header: ReceiptHeaderEvidence
        switch ReceiptPathSchemeParser.parseHeaderLine(firstLine) {
        case .parsed(let parsedHeader):
            header = parsedHeader
        case .unreadable(let reason):
            return .unreadable(reason: reason)
        }

        func strictBool(_ value: Any?) -> Bool? {
            guard let number = value as? NSNumber,
                  CFGetTypeID(number) == CFBooleanGetTypeID() else {
                return nil
            }
            return number.boolValue
        }

        func strictInt(_ value: Any?) -> Int? {
            guard let number = value as? NSNumber,
                  CFGetTypeID(number) != CFBooleanGetTypeID() else {
                return nil
            }
            return number.intValue
        }

        var sawCommitEvent = false
        var sawSummary = false
        var summaryCommitted = 0
        var summaryDuplicateNotCopied = 0
        var summaryStatus: String?
        var sawSessionFinished = false
        var finishedStatus: String?

        if lines.count > 1 {
            let lastIndex = lines.count - 1
            for index in 1..<lines.count {
                let lineData = trimTrailing(lines[index])
                guard !lineData.isEmpty else {
                    continue
                }
                guard let object = try? JSONSerialization.jsonObject(with: lineData),
                      let dictionary = object as? [String: Any] else {
                    if index == lastIndex && !sawSessionFinished {
                        break
                    }
                    return .unreadable(reason: "malformed JSON line")
                }
                guard let eventType = dictionary["event_type"] as? String else {
                    if index == lastIndex && !sawSessionFinished {
                        break
                    }
                    return .unreadable(reason: "missing event_type in receipt line")
                }
                if eventType == "FILE_COMMIT_STARTED" || eventType == "FILE_COMMITTED" {
                    let phase = dictionary["phase"] as? String
                    let executed = strictBool((dictionary["data"] as? [String: Any])?["executed"])
                    if phase == "commit" && executed == true {
                        sawCommitEvent = true
                    }
                } else if eventType == "SUMMARY",
                          let data = dictionary["data"] as? [String: Any],
                          let totals = data["totals_by_outcome"] as? [String: Any] {
                    summaryCommitted = strictInt(totals["committed"]) ?? 0
                    summaryDuplicateNotCopied = strictInt(totals["duplicate_not_copied"]) ?? 0
                    summaryStatus = data["status"] as? String
                    sawSummary = true
                } else if eventType == "SESSION_FINISHED" {
                    sawSessionFinished = true
                    finishedStatus = (dictionary["data"] as? [String: Any])?["status"] as? String
                }
            }
        }

        if header.dryRun {
            return .parsed(ReceiptBodyImpact(
                qualifiesAsLibraryEvidence: false,
                crashedWithCommit: false
            ))
        }

        let isCompleted: Bool
        if let finishedStatus {
            isCompleted = finishedStatus == "completed" && (summaryStatus == nil || summaryStatus == "completed")
        } else {
            isCompleted = summaryStatus == "completed"
        }
        let summaryImpact = summaryCommitted > 0 || (isCompleted && summaryDuplicateNotCopied > 0)
        let crashedWithCommit = !sawSessionFinished && sawCommitEvent
        let qualifies = sawSummary ? (summaryImpact || crashedWithCommit) : sawCommitEvent
        return .parsed(ReceiptBodyImpact(
            qualifiesAsLibraryEvidence: qualifies,
            crashedWithCommit: crashedWithCommit
        ))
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
