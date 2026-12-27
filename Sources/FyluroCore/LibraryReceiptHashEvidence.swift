import Foundation

public struct LibraryReceiptFileHash: Equatable, Sendable {
    public enum SourceEventType: String, Equatable, Sendable {
        case fileCommitted = "FILE_COMMITTED"
        case duplicateSkipped = "DUPLICATE_SKIPPED"
    }

    public let relativeLibraryPath: String
    public let hashSHA256: String
    public let sessionID: String
    public let recordedAt: Date
    public let sourceEventType: SourceEventType

    public init(
        relativeLibraryPath: String,
        hashSHA256: String,
        sessionID: String,
        recordedAt: Date,
        sourceEventType: SourceEventType
    ) {
        self.relativeLibraryPath = relativeLibraryPath
        self.hashSHA256 = hashSHA256
        self.sessionID = sessionID
        self.recordedAt = recordedAt
        self.sourceEventType = sourceEventType
    }
}

public struct LibraryFileHashChangedWarning: Equatable, Sendable {
    public let relativeSourcePath: String
    public let sourcePath: String
    public let finalPath: String
    public let bytes: Int64
    public let receiptHashSHA256: String
    public let diskHashSHA256: String
    public let receiptSessionID: String
    public let message: String

    public init(
        relativeSourcePath: String,
        sourcePath: String,
        finalPath: String,
        bytes: Int64,
        receiptHashSHA256: String,
        diskHashSHA256: String,
        receiptSessionID: String,
        message: String? = nil
    ) {
        self.relativeSourcePath = relativeSourcePath
        self.sourcePath = sourcePath
        self.finalPath = finalPath
        self.bytes = bytes
        self.receiptHashSHA256 = receiptHashSHA256
        self.diskHashSHA256 = diskHashSHA256
        self.receiptSessionID = receiptSessionID
        self.message = message ?? "Existing library file hash differs from prior receipt \(receiptSessionID); incoming file will be saved with a conflict suffix."
    }
}

public enum LibraryReceiptHashParser: Sendable {
    public struct ReceiptSessionContext: Equatable, Sendable {
        public let sessionID: String
        public let startedAt: Date
        public let destinationPath: String
        public let dryRun: Bool
        public let filmModeUsed: Bool

        public init(
            sessionID: String,
            startedAt: Date,
            destinationPath: String,
            dryRun: Bool,
            filmModeUsed: Bool
        ) {
            self.sessionID = sessionID
            self.startedAt = startedAt
            self.destinationPath = destinationPath
            self.dryRun = dryRun
            self.filmModeUsed = filmModeUsed
        }
    }

    private static let fileCommittedMarker = Data("FILE_COMMITTED".utf8)
    private static let duplicateSkippedMarker = Data("DUPLICATE_SKIPPED".utf8)
    private static let posixLocale = Locale(identifier: "en_US_POSIX")

    public static func normalizedRelativeLibraryPath(_ rawRelativePath: String) -> String {
        let trimmed = rawRelativePath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return normalizeComponent(trimmed)
    }

    public static func normalizedRelativeLibraryPath(directoryComponents: [String], filename: String) -> String {
        let parts = directoryComponents + [filename]
        return normalizedRelativeLibraryPath(parts.joined(separator: "/"))
    }

    public static func relativeLibraryPath(finalPath: String, destinationRoot: String) -> String? {
        let trimmedFinal = finalPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedRoot = destinationRoot.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedFinal.isEmpty, !trimmedRoot.isEmpty else {
            return nil
        }

        let finalComponents = strippingPrivatePrefix(
            URL(fileURLWithPath: trimmedFinal, isDirectory: false).standardized.pathComponents
        )
        let rootComponents = strippingPrivatePrefix(
            URL(fileURLWithPath: trimmedRoot, isDirectory: true).standardized.pathComponents
        )

        guard !rootComponents.isEmpty, finalComponents.count > rootComponents.count else {
            return nil
        }

        for index in 0..<rootComponents.count {
            if normalizeComponent(finalComponents[index]) != normalizeComponent(rootComponents[index]) {
                return nil
            }
        }

        let relativeComponents = Array(finalComponents.dropFirst(rootComponents.count))
        guard !relativeComponents.isEmpty else {
            return nil
        }
        for component in relativeComponents {
            if component.isEmpty || component == "." || component == ".." {
                return nil
            }
        }

        return normalizedRelativeLibraryPath(relativeComponents.joined(separator: "/"))
    }

    public static func parseSessionHeaderLine(_ lineData: Data) -> ReceiptSessionContext? {
        let trimmed = trimTrailingLineEndings(lineData)
        guard !trimmed.isEmpty,
              let object = try? JSONSerialization.jsonObject(with: trimmed),
              let dictionary = object as? [String: Any],
              let eventType = dictionary["event_type"] as? String,
              eventType == "SESSION_STARTED",
              let sessionID = nonEmptyString(dictionary["session_id"]),
              let timestampString = dictionary["timestamp"] as? String,
              let startedAt = parseISO8601Timestamp(timestampString),
              let data = dictionary["data"] as? [String: Any],
              let destinationPath = nonEmptyString(data["destination"]),
              let dryRun = strictBool(data["dry_run"]) else {
            return nil
        }

        let filmModeUsed = strictBool((data["film_mode"] as? [String: Any])?["used"]) ?? false
        return ReceiptSessionContext(
            sessionID: sessionID,
            startedAt: startedAt,
            destinationPath: destinationPath,
            dryRun: dryRun,
            filmModeUsed: filmModeUsed
        )
    }

    public static func parseFileHashEventLine(
        _ lineData: Data,
        session: ReceiptSessionContext
    ) -> LibraryReceiptFileHash? {
        guard !session.dryRun else {
            return nil
        }

        let trimmed = trimTrailingLineEndings(lineData)
        guard !trimmed.isEmpty else {
            return nil
        }

        guard trimmed.range(of: fileCommittedMarker) != nil
            || trimmed.range(of: duplicateSkippedMarker) != nil else {
            return nil
        }

        guard let object = try? JSONSerialization.jsonObject(with: trimmed),
              let dictionary = object as? [String: Any],
              let eventType = dictionary["event_type"] as? String,
              let data = dictionary["data"] as? [String: Any] else {
            return nil
        }

        let recordedAt: Date
        if let timestampString = dictionary["timestamp"] as? String,
           let parsedDate = parseISO8601Timestamp(timestampString) {
            recordedAt = parsedDate
        } else {
            recordedAt = session.startedAt
        }

        switch eventType {
        case LibraryReceiptFileHash.SourceEventType.fileCommitted.rawValue:
            guard (dictionary["phase"] as? String) == "commit",
                  strictBool(data["executed"]) == true else {
                return nil
            }
            let isCommitted: Bool
            if let outcome = data["outcome"] as? String {
                isCommitted = outcome == "committed"
            } else {
                isCommitted = (data["status"] as? String) == "committed"
            }
            guard isCommitted,
                  let finalPath = nonEmptyString(data["final_path"]),
                  let hash = normalizedSHA256Hex(data["hash_sha256_source"]) else {
                return nil
            }

            // Film Mode rewrites writable photo EXIF after verification (I-4), so the
            // committed on-disk bytes intentionally differ from hash_sha256_source.
            if session.filmModeUsed {
                let ext = (finalPath as NSString).pathExtension.lowercased()
                if FilmModeEligibility.writablePhotoExtensions.contains(ext),
                   !MediaSidecarSupport.transferExtensions.contains(ext) {
                    return nil
                }
            }

            guard let relativePath = relativeLibraryPath(
                finalPath: finalPath,
                destinationRoot: session.destinationPath
            ) else {
                return nil
            }

            return LibraryReceiptFileHash(
                relativeLibraryPath: relativePath,
                hashSHA256: hash,
                sessionID: session.sessionID,
                recordedAt: recordedAt,
                sourceEventType: .fileCommitted
            )

        case LibraryReceiptFileHash.SourceEventType.duplicateSkipped.rawValue:
            guard let hash = normalizedSHA256Hex(data["hash_sha256_source"]) else {
                return nil
            }
            guard let targetPath = nonEmptyString(data["duplicate_of_path"])
                ?? nonEmptyString(data["final_path"]) else {
                return nil
            }
            guard let relativePath = relativeLibraryPath(
                finalPath: targetPath,
                destinationRoot: session.destinationPath
            ) else {
                return nil
            }

            return LibraryReceiptFileHash(
                relativeLibraryPath: relativePath,
                hashSHA256: hash,
                sessionID: session.sessionID,
                recordedAt: recordedAt,
                sourceEventType: .duplicateSkipped
            )

        default:
            return nil
        }
    }

    public static func merge(
        existing: LibraryReceiptFileHash?,
        candidate: LibraryReceiptFileHash
    ) -> LibraryReceiptFileHash {
        guard let existing else {
            return candidate
        }

        if candidate.recordedAt != existing.recordedAt {
            return candidate.recordedAt > existing.recordedAt ? candidate : existing
        }

        if candidate.sourceEventType != existing.sourceEventType {
            switch (candidate.sourceEventType, existing.sourceEventType) {
            case (.fileCommitted, .duplicateSkipped):
                return candidate
            case (.duplicateSkipped, .fileCommitted):
                return existing
            case (.fileCommitted, .fileCommitted), (.duplicateSkipped, .duplicateSkipped):
                break
            }
        }

        return candidate.sessionID >= existing.sessionID ? candidate : existing
    }

    private static func strippingPrivatePrefix(_ components: [String]) -> [String] {
        // KI-16: macOS Foundation strips /private inconsistently between /var and /private/var.
        if components.count >= 2, components[0] == "/", components[1] == "private" {
            return ["/"] + Array(components.dropFirst(2))
        }
        return components
    }

    private static func normalizeComponent(_ value: String) -> String {
        value
            .precomposedStringWithCanonicalMapping
            .folding(options: [.caseInsensitive], locale: posixLocale)
    }

    private static func nonEmptyString(_ value: Any?) -> String? {
        guard let string = value as? String else {
            return nil
        }
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : string
    }

    private static func normalizedSHA256Hex(_ value: Any?) -> String? {
        guard let raw = value as? String else {
            return nil
        }
        let utf8 = raw.utf8
        guard utf8.count == 64 else {
            return nil
        }
        for byte in utf8 {
            let isDigit = byte >= 0x30 && byte <= 0x39
            let isLowerHex = byte >= 0x61 && byte <= 0x66
            let isUpperHex = byte >= 0x41 && byte <= 0x46
            if !isDigit && !isLowerHex && !isUpperHex {
                return nil
            }
        }
        return raw.lowercased()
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
}
