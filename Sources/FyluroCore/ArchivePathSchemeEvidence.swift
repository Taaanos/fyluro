import Foundation

public struct ReceiptHeaderEvidence: Equatable, Sendable {
    public let sessionID: String
    public let startedAt: Date
    public let pathSchemeString: String
    public let dryRun: Bool

    public init(
        sessionID: String,
        startedAt: Date,
        pathSchemeString: String,
        dryRun: Bool
    ) {
        self.sessionID = sessionID
        self.startedAt = startedAt
        self.pathSchemeString = pathSchemeString
        self.dryRun = dryRun
    }
}

public enum ReceiptHeaderParseResult: Equatable, Sendable {
    case parsed(ReceiptHeaderEvidence)
    case unreadable(reason: String)
}

public struct ReceiptBodyImpact: Equatable, Sendable {
    public let qualifiesAsLibraryEvidence: Bool
    public let crashedWithCommit: Bool

    public init(qualifiesAsLibraryEvidence: Bool, crashedWithCommit: Bool) {
        self.qualifiesAsLibraryEvidence = qualifiesAsLibraryEvidence
        self.crashedWithCommit = crashedWithCommit
    }
}

public enum ReceiptBodyParseResult: Equatable, Sendable {
    case parsed(ReceiptBodyImpact)
    case unreadable(reason: String)
}

public enum ArchivePathSchemeResolution: Equatable, Sendable {
    case noEvidence
    case detected(
        schemeString: String,
        parsedScheme: ImportPathScheme?,
        sessionID: String,
        recordedAt: Date,
        historyContainsMultipleSchemes: Bool
    )
    case unreadableReceipts(unreadableFiles: [String])
}

public enum PathSchemePreflightDecision: Equatable, Sendable {
    case allow
    case allowWithOverride(archiveScheme: String, chosenScheme: String)
    case allowWithUnreadableOverride(unreadableFiles: [String])
    case allowDryRunWithMismatchWarning(
        archiveScheme: String,
        parsedArchiveScheme: ImportPathScheme?,
        chosenScheme: String,
        historyContainsMultipleSchemes: Bool
    )
    case allowDryRunWithUnreadableWarning(unreadableFiles: [String])
    case blockMismatch(
        archiveScheme: String,
        parsedArchiveScheme: ImportPathScheme?,
        chosenScheme: String,
        historyContainsMultipleSchemes: Bool
    )
    case blockUnreadableReceipts(unreadableFiles: [String])
}

public enum PathSchemePreflightNotice: Equatable, Sendable {
    case none
    case overridden(archiveScheme: String, chosenScheme: String)
    case overriddenUnreadableReceipts(unreadableFiles: [String])
    case dryRunMismatch(
        archiveScheme: String,
        parsedArchiveScheme: ImportPathScheme?,
        chosenScheme: String,
        historyContainsMultipleSchemes: Bool
    )
    case dryRunUnreadableReceipts(unreadableFiles: [String])

    public var receiptPayload: [String: Any] {
        switch self {
        case .none:
            return [:]
        case .overridden(let archiveScheme, _):
            return [
                "path_scheme_override": true,
                "previous_path_scheme": archiveScheme,
            ]
        case .overriddenUnreadableReceipts(let files):
            return [
                "path_scheme_override": true,
                "unreadable_receipt_count": files.count,
                "unreadable_receipt_files": files,
            ]
        case .dryRunMismatch(let archiveScheme, _, _, _):
            return [
                "path_scheme_mismatch": true,
                "archive_path_scheme": archiveScheme,
            ]
        case .dryRunUnreadableReceipts(let files):
            return [
                "path_scheme_mismatch": true,
                "unreadable_receipt_count": files.count,
                "unreadable_receipt_files": files,
            ]
        }
    }
}

public enum ReceiptPathSchemeParser {
    public static func parseHeaderLine(_ lineData: Data) -> ReceiptHeaderParseResult {
        let envelope: ReceiptJSONParsing.SessionStartedEnvelope
        switch ReceiptJSONParsing.parseSessionStartedEnvelope(lineData) {
        case .parsed(let parsed):
            envelope = parsed
        case .unreadable(let reason):
            return .unreadable(reason: reason)
        }

        guard let pathSchemeString = ReceiptJSONParsing.nonEmptyString(envelope.data["path_scheme"]) else {
            return .unreadable(reason: "missing path_scheme in SESSION_STARTED")
        }

        guard let dryRun = ReceiptJSONParsing.strictBool(envelope.data["dry_run"]) else {
            return .unreadable(reason: "missing or invalid dry_run in SESSION_STARTED")
        }

        return .parsed(ReceiptHeaderEvidence(
            sessionID: envelope.sessionID,
            startedAt: envelope.startedAt,
            pathSchemeString: pathSchemeString,
            dryRun: dryRun
        ))
    }

    public static func parseReceiptBody(_ receiptData: Data) -> ReceiptBodyParseResult {
        var parser = ReceiptBodyStreamParser()
        _ = parser.feed(receiptData)
        return parser.finish()
    }
}

public enum ArchivePathSchemeEvaluator {
    public static func evaluate(
        resolution: ArchivePathSchemeResolution,
        chosenScheme: ImportPathScheme,
        dryRun: Bool,
        allowSchemeChange: Bool
    ) -> PathSchemePreflightDecision {
        let chosenSchemeString = chosenScheme.receiptPathSchemeString

        switch resolution {
        case .noEvidence:
            return .allow

        case .detected(let archiveScheme, let parsedArchiveScheme, _, _, let historyContainsMultipleSchemes):
            let effectiveParsedArchive = parsedArchiveScheme ?? ImportPathScheme.parseReceiptPathSchemeString(archiveScheme)
            if let effectiveParsedArchive {
                if effectiveParsedArchive.template == chosenScheme.template {
                    return .allow
                }
            } else if ImportPathScheme.schemesMatch(archiveScheme, chosenSchemeString) {
                return .allow
            }
            if dryRun {
                return .allowDryRunWithMismatchWarning(
                    archiveScheme: archiveScheme,
                    parsedArchiveScheme: effectiveParsedArchive,
                    chosenScheme: chosenSchemeString,
                    historyContainsMultipleSchemes: historyContainsMultipleSchemes
                )
            }
            if allowSchemeChange {
                return .allowWithOverride(
                    archiveScheme: archiveScheme,
                    chosenScheme: chosenSchemeString
                )
            }
            return .blockMismatch(
                archiveScheme: archiveScheme,
                parsedArchiveScheme: effectiveParsedArchive,
                chosenScheme: chosenSchemeString,
                historyContainsMultipleSchemes: historyContainsMultipleSchemes
            )

        case .unreadableReceipts(let files):
            if dryRun {
                return .allowDryRunWithUnreadableWarning(unreadableFiles: files)
            }
            if allowSchemeChange {
                return .allowWithUnreadableOverride(unreadableFiles: files)
            }
            return .blockUnreadableReceipts(unreadableFiles: files)
        }
    }
}
