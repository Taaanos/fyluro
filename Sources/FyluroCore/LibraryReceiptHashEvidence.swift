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

    public static let maxSummaryPayloadCount = 200

    public var receiptPayload: [String: Any] {
        [
            "path": relativeSourcePath,
            "source_path": sourcePath,
            "final_path": finalPath,
            "bytes": bytes,
            "hash_sha256_receipt": receiptHashSHA256,
            "hash_sha256_disk": diskHashSHA256,
            "receipt_session_id": receiptSessionID,
            "message": message,
        ]
    }

    public func receiptPayload(destinationRoot: String) -> [String: Any] {
        [
            "path": relativeSourcePath,
            "final_path": LibraryPathNormalizer.relativePath(of: finalPath, under: destinationRoot) ?? finalPath,
            "bytes": bytes,
            "hash_sha256_receipt": receiptHashSHA256,
            "hash_sha256_disk": diskHashSHA256,
            "receipt_session_id": receiptSessionID,
            "message": message,
        ]
    }

    public static func summaryReceiptFields(for warnings: [LibraryFileHashChangedWarning]) -> [String: Any] {
        guard !warnings.isEmpty else {
            return [:]
        }
        return [
            "library_file_hash_changed_count": warnings.count,
            "library_file_hash_changed": warnings.prefix(maxSummaryPayloadCount).map(\.receiptPayload),
        ]
    }

    public static func summaryReceiptFields(
        for warnings: [LibraryFileHashChangedWarning],
        destinationRoot: String
    ) -> [String: Any] {
        guard !warnings.isEmpty else {
            return [:]
        }
        return [
            "library_file_hash_changed_count": warnings.count,
            "library_file_hash_changed": warnings.prefix(maxSummaryPayloadCount).map {
                $0.receiptPayload(destinationRoot: destinationRoot)
            },
        ]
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

    public static func normalizedRelativeLibraryPath(_ rawRelativePath: String) -> String {
        let trimmed = rawRelativePath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return LibraryPathNormalizer.normalizedComponent(trimmed)
    }

    public static func normalizedRelativeLibraryPath(directoryComponents: [String], filename: String) -> String {
        let parts = directoryComponents + [filename]
        return normalizedRelativeLibraryPath(parts.joined(separator: "/"))
    }

    public static func validatedRelativeLibraryPath(_ rawPath: String) -> String? {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("/") else {
            return nil
        }
        let components = trimmed.split(separator: "/", omittingEmptySubsequences: false)
        guard !components.isEmpty else {
            return nil
        }
        for component in components {
            if component.isEmpty || component == "." || component == ".." {
                return nil
            }
        }
        return normalizedRelativeLibraryPath(trimmed)
    }

    public static func relativeLibraryPath(finalPath: String, destinationRoot: String) -> String? {
        let trimmedFinal = finalPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedRoot = destinationRoot.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedFinal.isEmpty, !trimmedRoot.isEmpty,
              let relative = LibraryPathNormalizer.relativePath(of: trimmedFinal, under: trimmedRoot) else {
            return nil
        }

        return normalizedRelativeLibraryPath(relative)
    }

    public static func parseSessionHeaderLine(_ lineData: Data) -> ReceiptSessionContext? {
        guard case .parsed(let envelope) = ReceiptJSONParsing.parseSessionStartedEnvelope(lineData),
              let destinationPath = ReceiptJSONParsing.nonEmptyString(envelope.data["destination"]),
              let dryRun = ReceiptJSONParsing.strictBool(envelope.data["dry_run"]) else {
            return nil
        }

        let filmModeUsed = ReceiptJSONParsing.strictBool((envelope.data["film_mode"] as? [String: Any])?["used"]) ?? false
        return ReceiptSessionContext(
            sessionID: envelope.sessionID,
            startedAt: envelope.startedAt,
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

        let trimmed = ReceiptJSONParsing.trimTrailingLineEndings(lineData)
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
           let parsedDate = ISO8601TimestampParser.parse(timestampString) {
            recordedAt = parsedDate
        } else {
            recordedAt = session.startedAt
        }

        switch eventType {
        case LibraryReceiptFileHash.SourceEventType.fileCommitted.rawValue:
            guard (dictionary["phase"] as? String) == "commit",
                  ReceiptJSONParsing.strictBool(data["verified"]) == true,
                  let rawFinalPath = ReceiptJSONParsing.nonEmptyString(data["final_path"]),
                  let relativePath = validatedRelativeLibraryPath(rawFinalPath),
                  let hash = normalizedSHA256Hex(data["hash_sha256"]) else {
                return nil
            }

            // Film Mode rewrites writable photo EXIF after verification (I-4), so the
            // committed on-disk bytes intentionally differ from hash_sha256.
            if session.filmModeUsed {
                let ext = (rawFinalPath as NSString).pathExtension.lowercased()
                if FilmModeEligibility.writablePhotoExtensions.contains(ext),
                   !MediaSidecarSupport.transferExtensions.contains(ext) {
                    return nil
                }
            }

            return LibraryReceiptFileHash(
                relativeLibraryPath: relativePath,
                hashSHA256: hash,
                sessionID: session.sessionID,
                recordedAt: recordedAt,
                sourceEventType: .fileCommitted
            )

        case LibraryReceiptFileHash.SourceEventType.duplicateSkipped.rawValue:
            guard let hash = normalizedSHA256Hex(data["hash_sha256"]),
                  let rawTargetPath = ReceiptJSONParsing.nonEmptyString(data["duplicate_of_path"]),
                  let relativePath = validatedRelativeLibraryPath(rawTargetPath) else {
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
}
