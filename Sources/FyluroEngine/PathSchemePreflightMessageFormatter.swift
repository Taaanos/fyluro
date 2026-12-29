import Foundation
import FyluroCore

public enum PathSchemePreflightMessageFormatter {
    public static func displayLabel(
        forRawScheme rawScheme: String,
        parsedScheme: ImportPathScheme?
    ) -> String {
        parsedScheme?.displayLabel
            ?? ImportPathScheme.parseReceiptPathSchemeString(rawScheme)?.displayLabel
            ?? rawScheme
    }

    public static func unreadableFileListSummary(
        _ files: [String],
        maxShown: Int = 5,
        transform: (String) -> String = { $0 }
    ) -> String {
        let preview = files.prefix(maxShown).map(transform).joined(separator: ", ")
        let suffix = files.count > maxShown ? " (and \(files.count - maxShown) more)" : ""
        return preview + suffix
    }

    public static func mismatchErrorDescription(
        archiveScheme: String,
        parsedArchiveScheme: ImportPathScheme?,
        chosenScheme: String,
        historyContainsMultipleSchemes: Bool
    ) -> String {
        let archiveLabel = displayLabel(forRawScheme: archiveScheme, parsedScheme: parsedArchiveScheme)
        let chosenLabel = displayLabel(forRawScheme: chosenScheme, parsedScheme: nil)
        var lines: [String] = [
            "Destination path scheme mismatch.",
            "Archive scheme: \(archiveLabel)",
            "Chosen scheme: \(chosenLabel)",
            "Duplicate detection is path-scoped, so using a different scheme will copy existing files to new paths.",
        ]
        if historyContainsMultipleSchemes {
            lines.append("Note: earlier archive receipts also contain another scheme.")
        }
        if let parsedArchiveScheme {
            if let matchingFlags = parsedArchiveScheme.cliMatchingArguments {
                if matchingFlags.isEmpty {
                    lines.append("To match the archive, use the default path scheme flags.")
                } else {
                    lines.append("To match the archive, pass: \(matchingFlags.joined(separator: " "))")
                }
                lines.append("To override for this run only, pass --allow-path-scheme-change.")
            } else {
                lines.append("This archive uses an app-only custom folder scheme. Open Fyluro.app to match it, or pass --allow-path-scheme-change to override for this run only.")
            }
        } else {
            lines.append("To override for this run only, pass --allow-path-scheme-change.")
        }
        return lines.joined(separator: "\n")
    }

    public static func unreadableReceiptsErrorDescription(unreadableFiles: [String]) -> String {
        let summary = unreadableFileListSummary(unreadableFiles, maxShown: 5)
        return "Cannot verify the archive path scheme because _ingest_receipts/ contains unreadable receipt files: \(summary). Pass --allow-path-scheme-change to proceed for this run only."
    }

    public static func dryRunWarning(
        for notice: PathSchemePreflightNotice,
        sanitize: (String) -> String = { $0 }
    ) -> String? {
        switch notice {
        case .none, .overridden, .overriddenUnreadableReceipts:
            return nil
        case .dryRunMismatch(
            let archiveScheme,
            let parsedArchiveScheme,
            let chosenScheme,
            let historyContainsMultipleSchemes
        ):
            let archiveLabel = displayLabel(forRawScheme: archiveScheme, parsedScheme: parsedArchiveScheme)
            let chosenLabel = displayLabel(forRawScheme: chosenScheme, parsedScheme: nil)
            var lines: [String] = [
                "warning: destination path scheme mismatch (dry run continued).",
                "  archive scheme: \(sanitize(archiveLabel))",
                "  chosen scheme: \(sanitize(chosenLabel))",
            ]
            if historyContainsMultipleSchemes {
                lines.append("  note: earlier archive receipts also contain another scheme.")
            }
            if let parsedArchiveScheme {
                if let matchingFlags = parsedArchiveScheme.cliMatchingArguments {
                    if matchingFlags.isEmpty {
                        lines.append("  to match the archive, use the default path scheme flags.")
                    } else {
                        lines.append("  to match the archive, pass: \(matchingFlags.joined(separator: " "))")
                    }
                    lines.append("  for a real run, match the archive scheme or pass --allow-path-scheme-change.")
                } else {
                    lines.append("  note: this archive uses an app-only custom folder scheme. Use Fyluro.app to match it, or pass --allow-path-scheme-change for a real run.")
                }
            } else {
                lines.append("  for a real run, match the archive scheme or pass --allow-path-scheme-change.")
            }
            return lines.joined(separator: "\n")
        case .dryRunUnreadableReceipts(let unreadableFiles):
            let summary = unreadableFileListSummary(unreadableFiles, maxShown: 5, transform: sanitize)
            return "warning: cannot verify archive path scheme because _ingest_receipts/ contains unreadable receipt files: \(summary) (dry run continued; a real run requires --allow-path-scheme-change)."
        }
    }
}
