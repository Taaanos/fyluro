import FyluroCore
import XCTest
@testable import FyluroEngine

final class PathSchemePreflightMessageFormatterTests: XCTestCase {
    func testDisplayLabelPrefersParsedSchemeThenParsesRawThenFallsBackToRaw() {
        let defaultScheme = ImportPathScheme.default
        let altScheme = ImportPathScheme(
            chronologicalLayout: .yearMonthNested,
            includeCameraFolder: false,
            splitPhotoCompression: false
        )

        XCTAssertEqual(
            PathSchemePreflightMessageFormatter.displayLabel(
                forRawScheme: "unparseable-raw",
                parsedScheme: defaultScheme
            ),
            defaultScheme.displayLabel
        )
        XCTAssertEqual(
            PathSchemePreflightMessageFormatter.displayLabel(
                forRawScheme: altScheme.receiptPathSchemeString,
                parsedScheme: nil
            ),
            altScheme.displayLabel
        )
        XCTAssertEqual(
            PathSchemePreflightMessageFormatter.displayLabel(
                forRawScheme: "{future_token}/<filename>",
                parsedScheme: nil
            ),
            "{future_token}/<filename>"
        )
    }

    func testUnreadableFileListSummaryHandlesLimitsAndTransform() {
        let files = ["a.ndjson", "b.ndjson", "c.ndjson", "d.ndjson", "e.ndjson", "f.ndjson"]

        XCTAssertEqual(
            PathSchemePreflightMessageFormatter.unreadableFileListSummary(["a.ndjson", "b.ndjson"], maxShown: 3),
            "a.ndjson, b.ndjson"
        )
        XCTAssertEqual(
            PathSchemePreflightMessageFormatter.unreadableFileListSummary(Array(files.prefix(3)), maxShown: 3),
            "a.ndjson, b.ndjson, c.ndjson"
        )
        XCTAssertEqual(
            PathSchemePreflightMessageFormatter.unreadableFileListSummary(files, maxShown: 3),
            "a.ndjson, b.ndjson, c.ndjson (and 3 more)"
        )
        XCTAssertEqual(
            PathSchemePreflightMessageFormatter.unreadableFileListSummary(
                ["bad\u{1b}.ndjson", "two.ndjson"],
                maxShown: 5,
                transform: TerminalTextSanitizer.sanitize
            ),
            "bad\\u{001B}.ndjson, two.ndjson"
        )
    }

    func testMismatchErrorDescriptionCoversDefaultFlagsCustomTemplateUnknownAndMultiHistory() throws {
        let defaultScheme = ImportPathScheme.default
        let flagScheme = ImportPathScheme(
            chronologicalLayout: .yearMonthNested,
            includeCameraFolder: false,
            splitPhotoCompression: true
        )
        let customTemplate = try FolderTemplate(canonicalString: "{YYYY}/{YYYY}-{MM}-{DD}/{camera_model}/{media_type}")
        let customScheme = ImportPathScheme(template: customTemplate)

        let defaultMessage = PathSchemePreflightMessageFormatter.mismatchErrorDescription(
            archiveScheme: defaultScheme.receiptPathSchemeString,
            parsedArchiveScheme: defaultScheme,
            chosenScheme: flagScheme.receiptPathSchemeString,
            historyContainsMultipleSchemes: false
        )
        XCTAssertTrue(defaultMessage.contains("Destination path scheme mismatch."))
        XCTAssertTrue(defaultMessage.contains("To match the archive, use the default path scheme flags."))
        XCTAssertFalse(defaultMessage.contains("another scheme"))

        let flagMessage = PathSchemePreflightMessageFormatter.mismatchErrorDescription(
            archiveScheme: flagScheme.receiptPathSchemeString,
            parsedArchiveScheme: flagScheme,
            chosenScheme: defaultScheme.receiptPathSchemeString,
            historyContainsMultipleSchemes: true
        )
        XCTAssertTrue(flagMessage.contains("Note: earlier archive receipts also contain another scheme."))
        XCTAssertTrue(flagMessage.contains("To match the archive, pass: --path-chronological YYYY/MM --path-no-camera --path-split-raw"))

        let customMessage = PathSchemePreflightMessageFormatter.mismatchErrorDescription(
            archiveScheme: customScheme.receiptPathSchemeString,
            parsedArchiveScheme: customScheme,
            chosenScheme: defaultScheme.receiptPathSchemeString,
            historyContainsMultipleSchemes: false
        )
        XCTAssertTrue(customMessage.contains("This archive uses an app-only custom folder scheme. Open Fyluro.app to match it"))

        let unknownMessage = PathSchemePreflightMessageFormatter.mismatchErrorDescription(
            archiveScheme: "{future_token}/<filename>",
            parsedArchiveScheme: nil,
            chosenScheme: defaultScheme.receiptPathSchemeString,
            historyContainsMultipleSchemes: false
        )
        XCTAssertTrue(unknownMessage.contains("Archive scheme: {future_token}/<filename>"))
        XCTAssertTrue(unknownMessage.contains("To override for this run only, pass --allow-path-scheme-change."))
        XCTAssertFalse(unknownMessage.contains("To match the archive"))
    }

    func testUnreadableReceiptsErrorDescriptionAndDryRunWarnings() throws {
        let files = (1...6).map { "bad-\($0).ndjson" }
        let errorText = PathSchemePreflightMessageFormatter.unreadableReceiptsErrorDescription(unreadableFiles: files)
        XCTAssertEqual(
            errorText,
            "Cannot verify the archive path scheme because _ingest_receipts/ contains unreadable receipt files: bad-1.ndjson, bad-2.ndjson, bad-3.ndjson, bad-4.ndjson, bad-5.ndjson (and 1 more). Pass --allow-path-scheme-change to proceed for this run only."
        )

        XCTAssertNil(PathSchemePreflightMessageFormatter.dryRunWarning(for: .none))
        XCTAssertNil(PathSchemePreflightMessageFormatter.dryRunWarning(for: .overridden(archiveScheme: "a", chosenScheme: "b")))
        XCTAssertNil(PathSchemePreflightMessageFormatter.dryRunWarning(for: .overriddenUnreadableReceipts(unreadableFiles: ["a"])))

        let defaultScheme = ImportPathScheme.default
        let flagScheme = ImportPathScheme(
            chronologicalLayout: .yearOnly,
            includeCameraFolder: false,
            splitPhotoCompression: false
        )
        let customScheme = ImportPathScheme(
            template: try FolderTemplate(canonicalString: "{YYYY}/{MM}/{camera_model}")
        )

        let flagWarning = try XCTUnwrap(PathSchemePreflightMessageFormatter.dryRunWarning(
            for: .dryRunMismatch(
                archiveScheme: flagScheme.receiptPathSchemeString,
                parsedArchiveScheme: flagScheme,
                chosenScheme: defaultScheme.receiptPathSchemeString,
                historyContainsMultipleSchemes: true
            ),
            sanitize: TerminalTextSanitizer.sanitize
        ))
        XCTAssertTrue(flagWarning.hasPrefix("warning: destination path scheme mismatch (dry run continued)."))
        XCTAssertTrue(flagWarning.contains("  note: earlier archive receipts also contain another scheme."))
        XCTAssertTrue(flagWarning.contains("  to match the archive, pass: --path-chronological YYYY --path-no-camera"))

        let customWarning = try XCTUnwrap(PathSchemePreflightMessageFormatter.dryRunWarning(
            for: .dryRunMismatch(
                archiveScheme: customScheme.receiptPathSchemeString,
                parsedArchiveScheme: customScheme,
                chosenScheme: defaultScheme.receiptPathSchemeString,
                historyContainsMultipleSchemes: false
            ),
            sanitize: TerminalTextSanitizer.sanitize
        ))
        XCTAssertTrue(customWarning.contains("app-only custom folder scheme"))

        let unknownWarning = try XCTUnwrap(PathSchemePreflightMessageFormatter.dryRunWarning(
            for: .dryRunMismatch(
                archiveScheme: "{future\u{0007}}/<filename>",
                parsedArchiveScheme: nil,
                chosenScheme: defaultScheme.receiptPathSchemeString,
                historyContainsMultipleSchemes: false
            ),
            sanitize: TerminalTextSanitizer.sanitize
        ))
        XCTAssertTrue(unknownWarning.contains("{future\\u{0007}}/<filename>"))

        let unreadableWarning = try XCTUnwrap(PathSchemePreflightMessageFormatter.dryRunWarning(
            for: .dryRunUnreadableReceipts(unreadableFiles: ["evil\u{001b}.ndjson"]),
            sanitize: TerminalTextSanitizer.sanitize
        ))
        XCTAssertEqual(
            unreadableWarning,
            "warning: cannot verify archive path scheme because _ingest_receipts/ contains unreadable receipt files: evil\\u{001B}.ndjson (dry run continued; a real run requires --allow-path-scheme-change)."
        )
    }
}
