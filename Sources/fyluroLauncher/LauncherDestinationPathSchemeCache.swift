import Foundation
import FyluroCore
import FyluroEngine

enum LauncherDestinationPathSchemeCacheLocation {
    static let environmentOverrideKey = "FYLURO_DESTINATION_SCHEME_CACHE_PATH"

    static func fileURL(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        devHooksState: LauncherDevHooks.State = .disabled,
        fileManager: FileManager = .default
    ) -> URL {
        if let override = environment[environmentOverrideKey]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !override.isEmpty {
            return URL(fileURLWithPath: override)
        }

        if case let .enabled(configuration) = devHooksState,
           let suiteName = configuration.defaultsSuiteName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !suiteName.isEmpty {
            return fileManager.temporaryDirectory
                .appendingPathComponent("fyluro-dev-path-scheme-cache-\(suiteName).plist", isDirectory: false)
        }

        // Keep unit and UI tests isolated from the developer's Application Support directory.
        if environment["XCTestConfigurationFilePath"] != nil {
            return fileManager.temporaryDirectory
                .appendingPathComponent("fyluro-test-path-scheme-cache-\(ProcessInfo.processInfo.processIdentifier).plist", isDirectory: false)
        }

        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return base
            .appendingPathComponent("Fyluro", isDirectory: true)
            .appendingPathComponent("DestinationPathSchemeCache.plist", isDirectory: false)
    }
}

enum LauncherDestinationCacheKey {
    static func makeKey(for destinationURL: URL) -> String {
        let resolvedURL = destinationURL.standardizedFileURL.resolvingSymlinksInPath()
        let resolvedPath = resolvedURL.path
        let resourceKeys: Set<URLResourceKey> = [.volumeUUIDStringKey, .volumeURLKey]

        if let values = try? resolvedURL.resourceValues(forKeys: resourceKeys),
           let volumeUUID = values.volumeUUIDString?.trimmingCharacters(in: .whitespacesAndNewlines),
           !volumeUUID.isEmpty,
           let volumeURL = values.volume {
            let volumePath = volumeURL.standardizedFileURL.resolvingSymlinksInPath().path
            let relativePath = relativePathComponent(for: resolvedPath, under: volumePath)
            return "uuid:\(volumeUUID)|rel:\(relativePath)"
        }

        return "path:\(resolvedPath)"
    }

    private static func relativePathComponent(for path: String, under rootPath: String) -> String {
        if path == rootPath {
            return ""
        }
        let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        if path.hasPrefix(prefix) {
            return String(path.dropFirst(prefix.count))
        }
        return path
    }
}

struct LauncherDestinationPathSchemeCacheEntry: Codable, Equatable, Sendable {
    let archiveSchemeString: String
    let sessionID: String
    let recordedAt: Date
    let historyContainsMultipleSchemes: Bool
    let fingerprint: DestinationReceiptsFingerprint
    let cachedAt: Date
}

protocol LauncherDestinationPathSchemeCaching: Sendable {
    func resolve(
        destinationURL: URL,
        inspector: any ArchivePathSchemeInspecting
    ) -> ArchivePathSchemeResolution

    func recordQualifyingRun(
        destinationURL: URL,
        schemeString: String,
        sessionID: String,
        recordedAt: Date,
        historyContainsMultipleSchemes: Bool,
        inspector: any ArchivePathSchemeInspecting
    )
}

struct LauncherDestinationPathSchemePlistCache: LauncherDestinationPathSchemeCaching {
    let fileURL: URL

    init(fileURL: URL = LauncherDestinationPathSchemeCacheLocation.fileURL()) {
        self.fileURL = fileURL
    }

    func resolve(
        destinationURL: URL,
        inspector: any ArchivePathSchemeInspecting
    ) -> ArchivePathSchemeResolution {
        let currentFingerprint = inspector.fingerprint(destinationURL: destinationURL)
        let key = LauncherDestinationCacheKey.makeKey(for: destinationURL)

        if !currentFingerprint.receiptsDirectoryExists || currentFingerprint.ndjsonFileCount == 0 {
            removeEntryIfPresent(forKey: key)
            return .noEvidence
        }

        var entries = loadEntries()
        if let cached = entries[key], cached.fingerprint == currentFingerprint {
            return .detected(
                schemeString: cached.archiveSchemeString,
                parsedScheme: ImportPathScheme.parseReceiptPathSchemeString(cached.archiveSchemeString),
                sessionID: cached.sessionID,
                recordedAt: cached.recordedAt,
                historyContainsMultipleSchemes: cached.historyContainsMultipleSchemes
            )
        }

        let inspection = inspector.inspect(destinationURL: destinationURL)
        switch inspection.resolution {
        case .detected(let schemeString, _, let sessionID, let recordedAt, let historyContainsMultipleSchemes):
            entries[key] = LauncherDestinationPathSchemeCacheEntry(
                archiveSchemeString: schemeString,
                sessionID: sessionID,
                recordedAt: recordedAt,
                historyContainsMultipleSchemes: historyContainsMultipleSchemes,
                fingerprint: inspection.fingerprint,
                cachedAt: Date()
            )
            saveEntries(entries)
        case .noEvidence:
            if entries.removeValue(forKey: key) != nil {
                saveEntries(entries)
            }
        case .unreadableReceipts:
            break
        }

        return inspection.resolution
    }

    func recordQualifyingRun(
        destinationURL: URL,
        schemeString: String,
        sessionID: String,
        recordedAt: Date,
        historyContainsMultipleSchemes: Bool,
        inspector: any ArchivePathSchemeInspecting
    ) {
        let currentFingerprint = inspector.fingerprint(destinationURL: destinationURL)
        guard currentFingerprint.receiptsDirectoryExists, currentFingerprint.ndjsonFileCount > 0 else {
            return
        }

        let key = LauncherDestinationCacheKey.makeKey(for: destinationURL)
        var entries = loadEntries()
        let previousEntry = entries[key]
        let combinedHistoryFlag = historyContainsMultipleSchemes
            || (previousEntry.map { !ImportPathScheme.schemesMatch($0.archiveSchemeString, schemeString) } ?? false)

        entries[key] = LauncherDestinationPathSchemeCacheEntry(
            archiveSchemeString: schemeString,
            sessionID: sessionID,
            recordedAt: recordedAt,
            historyContainsMultipleSchemes: combinedHistoryFlag,
            fingerprint: currentFingerprint,
            cachedAt: Date()
        )
        saveEntries(entries)
    }

    private func loadEntries() -> [String: LauncherDestinationPathSchemeCacheEntry] {
        guard let data = try? Data(contentsOf: fileURL) else {
            return [:]
        }
        let decoder = PropertyListDecoder()
        guard let entries = try? decoder.decode([String: LauncherDestinationPathSchemeCacheEntry].self, from: data) else {
            return [:]
        }
        return entries
    }

    private func saveEntries(_ entries: [String: LauncherDestinationPathSchemeCacheEntry]) {
        let fileManager = FileManager.default
        let directory = fileURL.deletingLastPathComponent()
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .xml
            let data = try encoder.encode(entries)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            // The cache is disposable; receipts in _ingest_receipts/ remain the source of truth.
            return
        }
    }

    private func removeEntryIfPresent(forKey key: String) {
        var entries = loadEntries()
        guard entries.removeValue(forKey: key) != nil else {
            return
        }
        saveEntries(entries)
    }
}
