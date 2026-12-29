import Foundation
import FyluroTestSupport
import XCTest
@testable import FyluroCore

final class FolderTemplateTests: XCTestCase {
    func testFixedSeedPropertyRoundTripAndCollapseHygiene() throws {
        var rng = SplitMix64RNG(seed: 0xAD11_2026)
        let dateTokens: [FolderTemplateToken] = [.year, .month, .day, .yearMonthCompact, .yearMonthDayCompact]
        let nonDateTokens: [FolderTemplateToken] = [.cameraModel, .mediaType, .rawSplit]
        let separators = FolderTemplateSeparator.allCases

        for iteration in 0..<250 {
            let segmentCount = 1 + rng.nextInt(upperBound: 8)
            var usedNonDate: Set<FolderTemplateToken> = []
            var segments: [FolderTemplateSegment] = []
            var hasDate = false

            for segIdx in 0..<segmentCount {
                let maxTokensInSegment = min(6, dateTokens.count + (nonDateTokens.count - usedNonDate.count))
                let tokenCount = 1 + rng.nextInt(upperBound: maxTokensInSegment)
                var segTokens: [FolderTemplateToken] = []
                for tokIdx in 0..<tokenCount {
                    var pool: [FolderTemplateToken] = dateTokens.filter { !segTokens.contains($0) }
                    for nd in nonDateTokens where !usedNonDate.contains(nd) && !segTokens.contains(nd) {
                        pool.append(nd)
                    }
                    // Force a date token on the very last slot if none exists yet.
                    let chosen: FolderTemplateToken
                    if !hasDate && segIdx == segmentCount - 1 && tokIdx == tokenCount - 1 {
                        chosen = rng.pick(dateTokens.filter { !segTokens.contains($0) })
                    } else {
                        chosen = rng.pick(pool)
                    }
                    segTokens.append(chosen)
                    if chosen.representsDate {
                        hasDate = true
                    } else {
                        usedNonDate.insert(chosen)
                    }
                }
                let continuations = segTokens.dropFirst().map { token in
                    FolderTemplateSegment.Continuation(separator: rng.pick(separators), token: token)
                }
                segments.append(FolderTemplateSegment(firstToken: segTokens[0], continuations: continuations))
            }

            let template = try FolderTemplate(segments: segments)
            let reparsed = try FolderTemplate(canonicalString: template.canonicalString)
            XCTAssertEqual(reparsed, template, "iteration \(iteration)")

            let receiptParsed = FolderTemplate.parseReceiptPathSchemeString(template.receiptPathSchemeString)
            XCTAssertEqual(receiptParsed, template, "iteration \(iteration)")

            let sampleDate = Date(timeIntervalSince1970: 1_780_000_000)
            for mediaType in [MediaType.photo, .video, .audio] {
                for date in [sampleDate, nil] as [Date?] {
                    let context = FolderTemplateRenderContext(
                        captureDate: date,
                        captureDateTimeZone: TimeZone(secondsFromGMT: 0) ?? .autoupdatingCurrent,
                        cameraLabel: "sony-ilce-7m4",
                        mediaType: mediaType,
                        photoCompressionBucket: mediaType == .photo ? (rng.nextBool() ? .raw : .nonRaw) : nil
                    )
                    let rendered = try template.renderDirectoryComponents(context: context)
                    XCTAssertFalse(rendered.isEmpty, "iteration \(iteration)")
                    for component in rendered {
                        XCTAssertFalse(component.isEmpty, "iteration \(iteration)")
                        XCTAssertFalse(component.hasPrefix("-"), "leading '-' in \(component)")
                        XCTAssertFalse(component.hasSuffix("-"), "trailing '-' in \(component)")
                        XCTAssertFalse(component.hasPrefix("_") && component != "_unsorted", "leading '_' in \(component)")
                        XCTAssertFalse(component.hasSuffix("_"), "trailing '_' in \(component)")
                        XCTAssertFalse(component.contains("--"), "doubled '--' in \(component)")
                        XCTAssertFalse(component.contains("__"), "doubled '__' in \(component)")
                        XCTAssertFalse(component.contains("-_"), "mixed '-_' in \(component)")
                        XCTAssertFalse(component.contains("_-"), "mixed '_-' in \(component)")
                        XCTAssertLessThanOrEqual(component.utf8.count, 255)
                    }
                    if date == nil {
                        XCTAssertEqual(rendered.first, "_unsorted")
                    }
                    if mediaType == .audio {
                        XCTAssertEqual(rendered.last, CameraLabeler.audioLabel)
                    }
                }
            }
        }
    }

    func testAllBuiltInPresetsPassThrowingValidation() throws {
        XCTAssertEqual(FolderTemplate.allV1Templates.count, 12)
        XCTAssertEqual(FolderTemplate.builtInPresets.count, 15)

        XCTAssertEqual(
            FolderTemplate.dayWithCameraPreset.canonicalString,
            "{YYYY}/{YYYY}-{MM}-{DD}/{camera_model}/{media_type}"
        )
        XCTAssertEqual(
            FolderTemplate.dayOnlyPreset.canonicalString,
            "{YYYY}/{YYYY}-{MM}-{DD}/{media_type}"
        )
        XCTAssertEqual(
            FolderTemplate.cameraFirstDayPreset.canonicalString,
            "{camera_model}/{YYYY}/{YYYY}-{MM}-{DD}/{media_type}"
        )
        XCTAssertTrue(FolderTemplate.builtInPresets.contains(FolderTemplate.dayWithCameraPreset))
        XCTAssertTrue(FolderTemplate.builtInPresets.contains(FolderTemplate.dayOnlyPreset))
        XCTAssertTrue(FolderTemplate.builtInPresets.contains(FolderTemplate.cameraFirstDayPreset))

        for preset in FolderTemplate.builtInPresets {
            let validated = try FolderTemplate(segments: preset.segments)
            XCTAssertEqual(validated, preset)
            XCTAssertEqual(try FolderTemplate(canonicalString: preset.canonicalString), preset)
            XCTAssertEqual(FolderTemplate.parseReceiptPathSchemeString(preset.receiptPathSchemeString), preset)
        }
    }

    func testValidationRejectsAllSevenInvalidGrammarClasses() {
        // 1. Segment count: 0 and 9.
        XCTAssertThrowsError(try FolderTemplate(segments: [])) { error in
            XCTAssertEqual(error as? FolderTemplateValidationError, .invalidSegmentCount(0))
        }
        let nineSegments = (0..<9).map { _ in FolderTemplateSegment(single: .year) }
        XCTAssertThrowsError(try FolderTemplate(segments: nineSegments)) { error in
            XCTAssertEqual(error as? FolderTemplateValidationError, .invalidSegmentCount(9))
        }

        // 2. Token count per segment: 7.
        let sevenTokens = FolderTemplateSegment(
            firstToken: .year,
            continuations: [
                .init(separator: .hyphen, token: .month),
                .init(separator: .hyphen, token: .day),
                .init(separator: .hyphen, token: .yearMonthCompact),
                .init(separator: .hyphen, token: .cameraModel),
                .init(separator: .hyphen, token: .mediaType),
                .init(separator: .hyphen, token: .rawSplit),
            ]
        )
        XCTAssertThrowsError(try FolderTemplate(segments: [sevenTokens])) { error in
            XCTAssertEqual(error as? FolderTemplateValidationError, .invalidTokenCountInSegment(segmentIndex: 0, count: 7))
        }

        // 3. Missing date token.
        XCTAssertThrowsError(try FolderTemplate(canonicalString: "{camera_model}/{media_type}")) { error in
            XCTAssertEqual(error as? FolderTemplateValidationError, .missingDateToken)
        }

        // 4. Free-form static literals.
        XCTAssertThrowsError(try FolderTemplate(canonicalString: "{YYYY}/Trip"))
        XCTAssertThrowsError(try FolderTemplate(canonicalString: "{YYYY}-trip"))
        XCTAssertThrowsError(try FolderTemplate(canonicalString: "/{YYYY}"))
        XCTAssertThrowsError(try FolderTemplate(canonicalString: "{YYYY}/"))
        XCTAssertThrowsError(try FolderTemplate(canonicalString: "{YYYY}//{MM}"))

        // 5. Duplicate non-date token across segments.
        XCTAssertThrowsError(try FolderTemplate(canonicalString: "{camera_model}/{YYYY}/{camera_model}")) { error in
            XCTAssertEqual(error as? FolderTemplateValidationError, .duplicateNonDateToken(.cameraModel))
        }

        // 6. Duplicate token in same segment.
        XCTAssertThrowsError(try FolderTemplate(canonicalString: "{YYYY}-{YYYY}")) { error in
            XCTAssertEqual(error as? FolderTemplateValidationError, .duplicateTokenInSameSegment(segmentIndex: 0, token: .year))
        }
        XCTAssertThrowsError(try FolderTemplate(canonicalString: "{YYYY}/{MM}_{MM}")) { error in
            XCTAssertEqual(error as? FolderTemplateValidationError, .duplicateTokenInSameSegment(segmentIndex: 1, token: .month))
        }

        // 7. Unknown tokens never fall back to DateFormatter.
        XCTAssertThrowsError(try FolderTemplate(canonicalString: "{YYYY}/{camera}")) { error in
            XCTAssertEqual(error as? FolderTemplateValidationError, .unknownToken("camera"))
        }
        XCTAssertThrowsError(try FolderTemplate(canonicalString: "{event_tag}/{YYYY}")) { error in
            XCTAssertEqual(error as? FolderTemplateValidationError, .unknownToken("event_tag"))
        }
        XCTAssertThrowsError(try FolderTemplate(canonicalString: "{YYYY-MM}")) { error in
            XCTAssertEqual(error as? FolderTemplateValidationError, .unknownToken("YYYY-MM"))
        }
    }

    func testAll12V1SchemesMatchLegacyReceiptStringsAndPaths() throws {
        let captureDate = makeUTCDate(year: 2026, month: 5, day: 28)
        let utc = TimeZone(secondsFromGMT: 0)!

        for layout in PathChronologicalLayout.allCases {
            let expectedChrono: [String]
            switch layout {
            case .yearYearMonthCompact: expectedChrono = ["2026", "202605"]
            case .yearMonthNested: expectedChrono = ["2026", "05"]
            case .yearOnly: expectedChrono = ["2026"]
            }

            for includeCamera in [true, false] {
                for splitRaw in [true, false] {
                    let scheme = ImportPathScheme(
                        chronologicalLayout: layout,
                        includeCameraFolder: includeCamera,
                        splitPhotoCompression: splitRaw
                    )
                    let camPart = includeCamera ? "/<Camera>" : ""
                    let rawPart = splitRaw ? "/<RAW|Non-RAW (Photos)>" : ""
                    let expectedReceipt = "\(layout.rawValue)\(camPart)/<Photos|Videos>\(rawPart)/<filename> ; _unsorted\(camPart)/<Photos|Videos>\(rawPart)/<filename>"
                    XCTAssertEqual(scheme.receiptPathSchemeString, expectedReceipt)
                    XCTAssertFalse(scheme.usesCustomTemplate)
                    XCTAssertNotNil(scheme.cliMatchingArguments)

                    let photoDirs = try scheme.template.renderDirectoryComponents(context: .init(
                        captureDate: captureDate,
                        captureDateTimeZone: utc,
                        cameraLabel: "sony-a7iv",
                        mediaType: .photo,
                        photoCompressionBucket: .raw
                    ))
                    var expectedPhoto = expectedChrono
                    if includeCamera { expectedPhoto.append("sony-a7iv") }
                    expectedPhoto.append("Photos")
                    if splitRaw { expectedPhoto.append("RAW") }
                    XCTAssertEqual(photoDirs, expectedPhoto)

                    let audioDirs = try scheme.template.renderDirectoryComponents(context: .init(
                        captureDate: captureDate,
                        captureDateTimeZone: utc,
                        cameraLabel: "sony-a7iv",
                        mediaType: .audio,
                        photoCompressionBucket: nil
                    ))
                    XCTAssertEqual(audioDirs, expectedChrono + ["audio"])

                    let undatedAudioDirs = try scheme.template.renderDirectoryComponents(context: .init(
                        captureDate: nil,
                        captureDateTimeZone: utc,
                        cameraLabel: "sony-a7iv",
                        mediaType: .audio,
                        photoCompressionBucket: nil
                    ))
                    XCTAssertEqual(undatedAudioDirs, ["_unsorted", "audio"])
                }
            }
        }
    }

    func testCollapseWorkedExamplesForVideos() throws {
        let captureDate = makeUTCDate(year: 2026, month: 5, day: 28)
        let utc = TimeZone(secondsFromGMT: 0)!

        func render(_ canonical: String) throws -> [String] {
            let template = try FolderTemplate(canonicalString: canonical)
            return try template.renderDirectoryComponents(context: .init(
                captureDate: captureDate,
                captureDateTimeZone: utc,
                cameraLabel: "sony-ilce-7m4",
                mediaType: .video,
                photoCompressionBucket: nil
            ))
        }

        XCTAssertEqual(try render("{YYYY}/{raw_split}"), ["2026"])
        XCTAssertEqual(try render("{YYYY}/{media_type}_{raw_split}"), ["2026", "Videos"])
        XCTAssertEqual(try render("{YYYY}/{raw_split}-{camera_model}"), ["2026", "sony-ilce-7m4"])
        XCTAssertEqual(try render("{YYYY}_{raw_split}-{camera_model}"), ["2026-sony-ilce-7m4"])
    }

    func testUnsortedAndAudioWorkedExamplesFromSpec() throws {
        let captureDate = makeUTCDate(year: 2026, month: 5, day: 28)
        let utc = TimeZone(secondsFromGMT: 0)!

        func renderUnsorted(_ canonical: String, mediaType: MediaType = .photo, bucket: PhotoCompressionBucket? = .raw) throws -> [String] {
            let template = try FolderTemplate(canonicalString: canonical)
            return try template.renderDirectoryComponents(context: .init(
                captureDate: nil,
                captureDateTimeZone: utc,
                cameraLabel: "sony-ilce-7m4",
                mediaType: mediaType,
                photoCompressionBucket: bucket
            ))
        }

        XCTAssertEqual(
            try renderUnsorted("{YYYY}/{YYYYMM}/{camera_model}/{media_type}/{raw_split}"),
            ["_unsorted", "sony-ilce-7m4", "Photos", "RAW"]
        )
        XCTAssertEqual(
            try renderUnsorted("{camera_model}/{YYYY}/{MM}/{media_type}"),
            ["_unsorted", "sony-ilce-7m4", "Photos"]
        )
        XCTAssertEqual(
            try renderUnsorted("{YYYY}-{MM}-{DD}_{camera_model}/{media_type}"),
            ["_unsorted", "sony-ilce-7m4", "Photos"]
        )
        XCTAssertEqual(
            try renderUnsorted("{YYYY}/{YYYY}-{MM}-{DD}"),
            ["_unsorted"]
        )
        XCTAssertEqual(
            try renderUnsorted("{YYYY}/{YYYY}-{MM}-{DD}", mediaType: .audio, bucket: nil),
            ["_unsorted", "audio"]
        )

        func renderAudio(_ canonical: String) throws -> [String] {
            let template = try FolderTemplate(canonicalString: canonical)
            return try template.renderDirectoryComponents(context: .init(
                captureDate: captureDate,
                captureDateTimeZone: utc,
                cameraLabel: "sony-ilce-7m4",
                mediaType: .audio,
                photoCompressionBucket: nil
            ))
        }

        XCTAssertEqual(try renderAudio("{YYYY}/{YYYYMM}/{camera_model}/{media_type}"), ["2026", "202605", "audio"])
        XCTAssertEqual(try renderAudio("{YYYY}/{YYYY}-{MM}-{DD}/{camera_model}/{media_type}"), ["2026", "2026-05-28", "audio"])
        XCTAssertEqual(try renderAudio("{YYYY}-{MM}_{camera_model}/{media_type}"), ["2026-05", "audio"])
    }

    func testMediaTypeCasingProbesOnlyWhenStandalone() throws {
        let captureDate = makeUTCDate(year: 2026, month: 5, day: 28)
        let utc = TimeZone(secondsFromGMT: 0)!

        var standaloneProbeCount = 0
        let standalone = try FolderTemplate(canonicalString: "{YYYY}/{media_type}")
        let standaloneResult = try standalone.renderDirectoryComponents(
            context: .init(
                captureDate: captureDate,
                captureDateTimeZone: utc,
                cameraLabel: "sony-a7iv",
                mediaType: .video,
                photoCompressionBucket: nil
            ),
            resolveStandaloneMediaType: { _, _ in
                standaloneProbeCount += 1
                return "videos"
            }
        )
        XCTAssertEqual(standaloneProbeCount, 1)
        XCTAssertEqual(standaloneResult, ["2026", "videos"])

        var combinedProbeCount = 0
        let combined = try FolderTemplate(canonicalString: "{YYYY}/{media_type}_{raw_split}")
        let combinedResult = try combined.renderDirectoryComponents(
            context: .init(
                captureDate: captureDate,
                captureDateTimeZone: utc,
                cameraLabel: "sony-a7iv",
                mediaType: .video,
                photoCompressionBucket: nil
            ),
            resolveStandaloneMediaType: { _, _ in
                combinedProbeCount += 1
                return "videos"
            }
        )
        XCTAssertEqual(combinedProbeCount, 0)
        XCTAssertEqual(combinedResult, ["2026", "Videos"])
    }

    func testDefenseInDepthSanitizationAndReservedNames() throws {
        let cleaned = try FolderTemplate.sanitizeRenderedComponent("..a/b\\c:d?e*f<g>h|i\"j\u{202E}k.. ", isTopLevel: false)
        XCTAssertEqual(cleaned, "abcdefghijk")

        let emojiPrefix = String(repeating: "📷", count: 80) // 320 UTF-8 bytes
        let truncated = try FolderTemplate.sanitizeRenderedComponent(emojiPrefix, isTopLevel: false)
        XCTAssertLessThanOrEqual(truncated.utf8.count, 255)
        XCTAssertEqual(truncated.utf8.count % 4, 0, "Must truncate on a Unicode Character boundary")

        XCTAssertThrowsError(try FolderTemplate.sanitizeRenderedComponent("_ingest_staging", isTopLevel: true)) { error in
            XCTAssertEqual(error as? FolderTemplateRenderError, .reservedTopLevelComponent("_ingest_staging"))
        }
        XCTAssertThrowsError(try FolderTemplate.sanitizeRenderedComponent("_ingest_receipts", isTopLevel: true)) { error in
            XCTAssertEqual(error as? FolderTemplateRenderError, .reservedTopLevelComponent("_ingest_receipts"))
        }
        XCTAssertThrowsError(try FolderTemplate.sanitizeRenderedComponent("_unsorted", isTopLevel: true)) { error in
            XCTAssertEqual(error as? FolderTemplateRenderError, .reservedTopLevelComponent("_unsorted"))
        }
        XCTAssertThrowsError(try FolderTemplate.sanitizeRenderedComponent("..", isTopLevel: false))
        XCTAssertThrowsError(try FolderTemplate.sanitizeRenderedComponent("///", isTopLevel: false))
    }

    func testFilmModeUsesUTCForDayTokensAndSidecarsInheritPrimaryDirectory() throws {
        let destRoot = URL(fileURLWithPath: "/tmp/fyluro-template-test-dest", isDirectory: true)
        let template = try FolderTemplate(canonicalString: "{YYYY}/{YYYY}-{MM}-{DD}/{YYYYMMDD}/{camera_model}/{media_type}_{raw_split}")
        let planner = DestinationPathPlanner(pathScheme: ImportPathScheme(template: template))

        let filmOverride = FilmModeOverride(
            year: 2026,
            month: 5,
            camera: "Leica M6",
            filmStock: "Portra 400",
            iso: 400,
            creator: nil,
            copyright: nil
        )
        let photoMeta = PhotoMetadata(
            captureDateTime: filmOverride.captureDate,
            captureDateSource: .filmModeOverride,
            cameraMake: nil,
            cameraModel: filmOverride.camera,
            cameraSerial: nil
        )
        let rawCandidate = MediaCandidate(
            absolutePath: "/card/DCIM/R0001.DNG",
            relativePath: "DCIM/R0001.DNG",
            mediaType: .photo,
            sizeBytes: 100,
            mtime: filmOverride.captureDate,
            photoMetadata: photoMeta
        )
        let sidecarCandidate = MediaCandidate(
            absolutePath: "/card/DCIM/R0001.XMP",
            relativePath: "DCIM/R0001.XMP",
            mediaType: .photo,
            sizeBytes: 20,
            mtime: filmOverride.captureDate,
            photoMetadata: photoMeta
        )

        let plan = planner.plan(
            destRoot: destRoot,
            sessionID: "film-s1",
            files: [
                .init(candidate: rawCandidate, cameraLabel: "leica-m6", photoCompressionBucketOverride: .raw),
                .init(candidate: sidecarCandidate, cameraLabel: "leica-m6", photoCompressionBucketOverride: .raw),
            ]
        )

        XCTAssertEqual(plan.files.count, 2)
        let expectedDir = "/tmp/fyluro-template-test-dest/2026/2026-05-01/20260501/leica-m6/Photos_RAW"
        XCTAssertEqual(plan.files[0].finalPath, "\(expectedDir)/R0001.DNG")
        XCTAssertEqual(plan.files[1].finalPath, "\(expectedDir)/R0001.XMP")
    }

    private func makeUTCDate(year: Int, month: Int, day: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
    }
}
