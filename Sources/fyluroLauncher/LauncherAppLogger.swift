import AppKit
import Foundation
import FyluroEngine
import OSLog
import UniformTypeIdentifiers

enum LauncherLogLevel: String, Sendable, Equatable, CaseIterable {
    case debug
    case info
    case warn
    case error

    var osLogType: OSLogType {
        switch self {
        case .debug:
            return .debug
        case .info:
            return .info
        case .warn:
            // Keep routine fallback warnings in RAM to avoid SSD writes on large cards.
            return .info
        case .error:
            return .error
        }
    }
}

enum LauncherLogCategory: String, Sendable, Equatable, CaseIterable {
    case app
    case engine
}

struct LauncherLogEntry: Sendable, Equatable {
    let timestamp: Date
    let level: LauncherLogLevel
    let category: LauncherLogCategory
    let message: String
    let metadata: [String: String]
}

struct LauncherLogRingBuffer: Sendable {
    let capacity: Int
    private var storage: [LauncherLogEntry?]
    private var nextWriteIndex = 0
    private var storedCount = 0

    init(capacity: Int = LauncherAppLogger.defaultCapacity) {
        let clamped = max(1, capacity)
        self.capacity = clamped
        self.storage = Array(repeating: nil, count: clamped)
    }

    var count: Int {
        storedCount
    }

    mutating func append(_ entry: LauncherLogEntry) {
        storage[nextWriteIndex] = entry
        nextWriteIndex = (nextWriteIndex + 1) % capacity
        storedCount = min(storedCount + 1, capacity)
    }

    func snapshot() -> [LauncherLogEntry] {
        guard storedCount > 0 else {
            return []
        }

        var result: [LauncherLogEntry] = []
        result.reserveCapacity(storedCount)
        let startIndex = storedCount == capacity ? nextWriteIndex : 0
        for offset in 0..<storedCount {
            let index = (startIndex + offset) % capacity
            if let entry = storage[index] {
                result.append(entry)
            }
        }
        return result
    }

    mutating func clear() {
        storage = Array(repeating: nil, count: capacity)
        nextWriteIndex = 0
        storedCount = 0
    }
}

enum LauncherLogExporter {
    static func formatOSLogMessage(
        level: LauncherLogLevel,
        message: String,
        metadata: [String: String]
    ) -> String {
        let cleanMessage = singleLine(message)
        if metadata.isEmpty {
            return "[\(level.rawValue)] \(cleanMessage)"
        }

        let pairs = metadata
            .sorted(by: { $0.key < $1.key })
            .map { "\(singleLine($0.key))=\(singleLine($0.value))" }
            .joined(separator: " ")
        return "[\(level.rawValue)] \(cleanMessage) \(pairs)"
    }

    static func encodeNDJSON(entries: [LauncherLogEntry]) throws -> Data {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        var output = Data()
        for entry in entries {
            let payload: [String: Any] = [
                "timestamp": formatter.string(from: entry.timestamp),
                "level": entry.level.rawValue,
                "category": entry.category.rawValue,
                "message": entry.message,
                "metadata": entry.metadata,
            ]
            let lineData = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
            output.append(lineData)
            output.append(0x0A)
        }
        return output
    }

    static func defaultExportFilename(at date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return "fyluro-logs-\(formatter.string(from: date)).ndjson"
    }

    static func writeNDJSON(entries: [LauncherLogEntry], to url: URL) throws {
        let data = try encodeNDJSON(entries: entries)
        try data.write(to: url, options: .atomic)
    }

    @MainActor
    static func exportWithSavePanel(from logger: LauncherAppLogger) {
        let panel = NSSavePanel()
        panel.title = "Export Fyluro Logs"
        panel.prompt = "Export"
        panel.nameFieldStringValue = defaultExportFilename()
        panel.allowedContentTypes = [UTType(filenameExtension: "ndjson") ?? .plainText, .plainText]
        panel.canCreateDirectories = true

        guard panel.runModal() == .OK, let url = panel.url else {
            return
        }

        let entries = logger.snapshotEntries()
        do {
            try writeNDJSON(entries: entries, to: url)
            logger.logApp(
                .info,
                "log_exported",
                metadata: [
                    "path": url.path,
                    "entry_count": String(entries.count),
                ]
            )
        } catch {
            logger.logApp(
                .error,
                "log_export_failed",
                metadata: [
                    "path": url.path,
                    "error": error.localizedDescription,
                ]
            )
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Could not export logs."
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }

    private static func singleLine(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
    }
}

// Thread-safe: mutable ring buffer state is guarded by NSLock; os.Logger and closures are Sendable.
final class LauncherAppLogger: IngestLogging, @unchecked Sendable {
    static let defaultSubsystem: String = Bundle.main.bundleIdentifier ?? "com.thanosam.fyluro"
    static let defaultCapacity = 5_000

    private let lock = NSLock()
    private var buffer: LauncherLogRingBuffer
    private let clock: @Sendable () -> Date
    private let emitOSLog: @Sendable (LauncherLogCategory, OSLogType, String) -> Void

    init(
        subsystem: String = LauncherAppLogger.defaultSubsystem,
        capacity: Int = LauncherAppLogger.defaultCapacity,
        clock: @escaping @Sendable () -> Date = { Date() },
        emitOSLog: (@Sendable (LauncherLogCategory, OSLogType, String) -> Void)? = nil
    ) {
        self.buffer = LauncherLogRingBuffer(capacity: capacity)
        self.clock = clock
        if let emitOSLog {
            self.emitOSLog = emitOSLog
        } else {
            let appLogger = Logger(subsystem: subsystem, category: LauncherLogCategory.app.rawValue)
            let engineLogger = Logger(subsystem: subsystem, category: LauncherLogCategory.engine.rawValue)
            self.emitOSLog = { category, logType, formatted in
                switch category {
                case .app:
                    // Mark formatted text public so OSLog preserves full paths.
                    appLogger.log(level: logType, "\(formatted, privacy: .public)")
                case .engine:
                    engineLogger.log(level: logType, "\(formatted, privacy: .public)")
                }
            }
        }
    }

    func record(
        category: LauncherLogCategory,
        level: LauncherLogLevel,
        message: String,
        metadata: [String: String] = [:]
    ) {
        let entry = LauncherLogEntry(
            timestamp: clock(),
            level: level,
            category: category,
            message: message,
            metadata: metadata
        )
        lock.lock()
        buffer.append(entry)
        lock.unlock()

        let formatted = LauncherLogExporter.formatOSLogMessage(
            level: level,
            message: message,
            metadata: metadata
        )
        emitOSLog(category, level.osLogType, formatted)
    }

    func logApp(_ level: LauncherLogLevel, _ message: String, metadata: [String: String] = [:]) {
        record(category: .app, level: level, message: message, metadata: metadata)
    }

    func debug(_ message: String, metadata: [String: String]) {
        record(category: .engine, level: .debug, message: message, metadata: metadata)
    }

    func info(_ message: String, metadata: [String: String]) {
        record(category: .engine, level: .info, message: message, metadata: metadata)
    }

    func warn(_ message: String, metadata: [String: String]) {
        record(category: .engine, level: .warn, message: message, metadata: metadata)
    }

    func error(_ message: String, metadata: [String: String]) {
        record(category: .engine, level: .error, message: message, metadata: metadata)
    }

    func snapshotEntries() -> [LauncherLogEntry] {
        lock.lock()
        defer { lock.unlock() }
        return buffer.snapshot()
    }
}
