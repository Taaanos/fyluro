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
        let trimmed = trimTrailingLineEndings(lineData)
        guard !trimmed.isEmpty else {
            return .unreadable(reason: "empty receipt header")
        }

        guard let object = try? JSONSerialization.jsonObject(with: trimmed),
              let dictionary = object as? [String: Any] else {
            return .unreadable(reason: "invalid JSON in receipt header")
        }

        guard let eventType = dictionary["event_type"] as? String,
              eventType == "SESSION_STARTED" else {
            return .unreadable(reason: "first receipt event is not SESSION_STARTED")
        }

        guard let sessionID = dictionary["session_id"] as? String,
              !sessionID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .unreadable(reason: "missing session_id in SESSION_STARTED")
        }

        guard let timestampString = dictionary["timestamp"] as? String,
              let startedAt = parseISO8601Timestamp(timestampString) else {
            return .unreadable(reason: "missing or invalid timestamp in SESSION_STARTED")
        }

        guard let data = dictionary["data"] as? [String: Any] else {
            return .unreadable(reason: "missing data object in SESSION_STARTED")
        }

        guard let pathSchemeString = data["path_scheme"] as? String,
              !pathSchemeString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .unreadable(reason: "missing path_scheme in SESSION_STARTED")
        }

        guard let dryRun = strictBool(data["dry_run"]) else {
            return .unreadable(reason: "missing or invalid dry_run in SESSION_STARTED")
        }

        return .parsed(ReceiptHeaderEvidence(
            sessionID: sessionID,
            startedAt: startedAt,
            pathSchemeString: pathSchemeString,
            dryRun: dryRun
        ))
    }

    public static func parseReceiptBody(_ receiptData: Data) -> ReceiptBodyParseResult {
        let lines = nonEmptyLines(in: receiptData)
        guard let firstLine = lines.first else {
            return .unreadable(reason: "empty receipt")
        }

        let header: ReceiptHeaderEvidence
        switch parseHeaderLine(firstLine) {
        case .parsed(let parsedHeader):
            header = parsedHeader
        case .unreadable(let reason):
            return .unreadable(reason: reason)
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
                let lineData = trimTrailingLineEndings(lines[index])
                guard !lineData.isEmpty else {
                    continue
                }

                guard let object = try? JSONSerialization.jsonObject(with: lineData),
                      let dictionary = object as? [String: Any] else {
                    // A process crash can truncate the final NDJSON line before SESSION_FINISHED.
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
        let qualifies: Bool
        if sawSummary {
            qualifies = summaryImpact || crashedWithCommit
        } else {
            qualifies = sawCommitEvent
        }

        return .parsed(ReceiptBodyImpact(
            qualifiesAsLibraryEvidence: qualifies,
            crashedWithCommit: crashedWithCommit
        ))
    }

    private static func trimTrailingLineEndings(_ data: Data) -> Data {
        var endIndex = data.endIndex
        while endIndex > data.startIndex {
            let previousIndex = data.index(before: endIndex)
            let byte = data[previousIndex]
            if byte == 0x0A || byte == 0x0D {
                endIndex = previousIndex
            } else {
                break
            }
        }
        return data[data.startIndex..<endIndex]
    }

    private static func nonEmptyLines(in data: Data) -> [Data] {
        var lines: [Data] = []
        var lineStart = data.startIndex
        var cursor = data.startIndex

        while cursor < data.endIndex {
            if data[cursor] == 0x0A {
                let slice = trimTrailingLineEndings(data[lineStart..<cursor])
                if !slice.isEmpty {
                    lines.append(Data(slice))
                }
                lineStart = data.index(after: cursor)
            }
            cursor = data.index(after: cursor)
        }

        if lineStart < data.endIndex {
            let tail = trimTrailingLineEndings(data[lineStart..<data.endIndex])
            if !tail.isEmpty {
                lines.append(Data(tail))
            }
        }

        return lines
    }

    private static func parseISO8601Timestamp(_ raw: String) -> Date? {
        let fractionalFormatter = ISO8601DateFormatter()
        fractionalFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractionalFormatter.date(from: raw) {
            return date
        }

        let standardFormatter = ISO8601DateFormatter()
        standardFormatter.formatOptions = [.withInternetDateTime]
        return standardFormatter.date(from: raw)
    }

    private static func strictBool(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber else {
            return nil
        }
        guard CFGetTypeID(number) == CFBooleanGetTypeID() else {
            return nil
        }
        return number.boolValue
    }

    private static func strictInt(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber else {
            return nil
        }
        guard CFGetTypeID(number) != CFBooleanGetTypeID() else {
            return nil
        }
        return number.intValue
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
            } else if archiveScheme == chosenSchemeString {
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
