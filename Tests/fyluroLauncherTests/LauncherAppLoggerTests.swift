import Foundation
import FyluroCore
import FyluroEngine
import OSLog
import XCTest
@testable import fyluroLauncher

private final class CapturedOSLogEvents: @unchecked Sendable {
    // Thread-safe: all reads and writes are guarded by NSLock.
    private let lock = NSLock()
    private var storage: [(category: LauncherLogCategory, level: OSLogType, message: String)] = []

    func append(category: LauncherLogCategory, level: OSLogType, message: String) {
        lock.lock()
        storage.append((category, level, message))
        lock.unlock()
    }

    func snapshot() -> [(category: LauncherLogCategory, level: OSLogType, message: String)] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

private struct InMemoryDestinationPathSchemeCache: LauncherDestinationPathSchemeCaching {
    func resolve(
        destinationURL: URL,
        inspector: any ArchivePathSchemeInspecting
    ) -> ArchivePathSchemeResolution {
        .noEvidence
    }

    func recordQualifyingRun(
        destinationURL: URL,
        schemeString: String,
        sessionID: String,
        recordedAt: Date,
        historyContainsMultipleSchemes: Bool,
        inspector: any ArchivePathSchemeInspecting
    ) {}
}

final class LauncherAppLoggerTests: XCTestCase {
    func testRingBufferEvictsOldestEntriesAndPreservesOrder() {
        var buffer = LauncherLogRingBuffer(capacity: 3)
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)

        for index in 1...5 {
            buffer.append(
                LauncherLogEntry(
                    timestamp: baseDate.addingTimeInterval(TimeInterval(index)),
                    level: .info,
                    category: .app,
                    message: "event_\(index)",
                    metadata: ["index": String(index)]
                )
            )
        }

        XCTAssertEqual(buffer.count, 3)
        let snapshot = buffer.snapshot()
        XCTAssertEqual(snapshot.map(\.message), ["event_3", "event_4", "event_5"])
        XCTAssertEqual(snapshot.map { $0.metadata["index"] }, ["3", "4", "5"])

        buffer.clear()
        XCTAssertEqual(buffer.count, 0)
        XCTAssertTrue(buffer.snapshot().isEmpty)
    }

    func testOSLogTypeMappingKeepsRoutineLevelsInRAMOnly() {
        XCTAssertEqual(LauncherLogLevel.debug.osLogType, .debug)
        XCTAssertEqual(LauncherLogLevel.info.osLogType, .info)
        XCTAssertEqual(LauncherLogLevel.warn.osLogType, .info)
        XCTAssertEqual(LauncherLogLevel.error.osLogType, .error)

        let captured = CapturedOSLogEvents()
        let logger = LauncherAppLogger(
            subsystem: "com.thanosam.fyluro.tests",
            capacity: 10,
            clock: { Date(timeIntervalSince1970: 1_700_000_000) },
            emitOSLog: { category, level, message in
                captured.append(category: category, level: level, message: message)
            }
        )

        let samplePath = "/Volumes/My Card/DCIM/100PHOTO/IMG_0001.JPG"
        logger.debug("scan_debug", metadata: ["path": samplePath])
        logger.info("scan_info", metadata: ["path": samplePath])
        logger.warn("scan_warn", metadata: ["path": samplePath])
        logger.error("scan_error", metadata: ["path": samplePath])
        logger.logApp(.info, "app_event", metadata: ["path": samplePath])

        let events = captured.snapshot()
        XCTAssertEqual(events.count, 5)

        XCTAssertEqual(events[0].category, .engine)
        XCTAssertEqual(events[0].level, .debug)
        XCTAssertTrue(events[0].message.contains("[debug] scan_debug"))
        XCTAssertTrue(events[0].message.contains(samplePath))

        XCTAssertEqual(events[1].category, .engine)
        XCTAssertEqual(events[1].level, .info)
        XCTAssertTrue(events[1].message.contains("[info] scan_info"))

        XCTAssertEqual(events[2].category, .engine)
        XCTAssertEqual(events[2].level, .info)
        XCTAssertNotEqual(events[2].level, .default)
        XCTAssertTrue(events[2].message.contains("[warn] scan_warn"))

        XCTAssertEqual(events[3].category, .engine)
        XCTAssertEqual(events[3].level, .error)
        XCTAssertTrue(events[3].message.contains("[error] scan_error"))

        XCTAssertEqual(events[4].category, .app)
        XCTAssertEqual(events[4].level, .info)
        XCTAssertTrue(events[4].message.contains("app_event"))
        XCTAssertTrue(events[4].message.contains(samplePath))
    }

    func testNDJSONExportPreservesFullPathsAndParsesCleanly() throws {
        let fixedDate = Date(timeIntervalSince1970: 1_700_000_000.123)
        let logger = LauncherAppLogger(
            subsystem: "com.thanosam.fyluro.tests",
            capacity: 10,
            clock: { fixedDate },
            emitOSLog: { _, _, _ in }
        )

        let unicodePath = "/Volumes/Sony α7C II/DCIM/100MSDCF/Café Shot 01.ARW"
        let destPath = "/Volumes/Archive Drive/Photos/2026/202612/Café Shot 01.ARW"

        logger.logApp(.info, "source_selected", metadata: ["path": unicodePath])
        logger.warn("metadata_fallback", metadata: ["source": unicodePath, "dest": destPath])

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("fyluro-log-export-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let exportURL = tempDir.appendingPathComponent(LauncherLogExporter.defaultExportFilename(at: fixedDate))
        try LauncherLogExporter.writeNDJSON(entries: logger.snapshotEntries(), to: exportURL)

        let rawContent = try String(contentsOf: exportURL, encoding: .utf8)
        let lines = rawContent.split(separator: "\n", omittingEmptySubsequences: true)
        XCTAssertEqual(lines.count, 2)

        let first = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(lines[0].utf8)) as? [String: Any]
        )
        XCTAssertEqual(first["level"] as? String, "info")
        XCTAssertEqual(first["category"] as? String, "app")
        XCTAssertEqual(first["message"] as? String, "source_selected")
        XCTAssertNotNil(first["timestamp"] as? String)
        let firstMeta = try XCTUnwrap(first["metadata"] as? [String: String])
        XCTAssertEqual(firstMeta["path"], unicodePath)

        let second = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(lines[1].utf8)) as? [String: Any]
        )
        XCTAssertEqual(second["level"] as? String, "warn")
        XCTAssertEqual(second["category"] as? String, "engine")
        XCTAssertEqual(second["message"] as? String, "metadata_fallback")
        let secondMeta = try XCTUnwrap(second["metadata"] as? [String: String])
        XCTAssertEqual(secondMeta["source"], unicodePath)
        XCTAssertEqual(secondMeta["dest"], destPath)
    }

    @MainActor
    func testViewModelWiresAppLoggerIntoIngestSession() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("fyluro-vm-logger-\(UUID().uuidString)", isDirectory: true)
        let sourceURL = tempRoot.appendingPathComponent("source", isDirectory: true)
        let destinationURL = tempRoot.appendingPathComponent("destination", isDirectory: true)
        let dcimURL = sourceURL.appendingPathComponent("DCIM/100PHOTO", isDirectory: true)
        try FileManager.default.createDirectory(at: dcimURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destinationURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let imageURL = dcimURL.appendingPathComponent("IMG_0001.JPG")
        let tinyPayload = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0xFF, 0xD9])
        try tinyPayload.write(to: imageURL)

        let suiteName = "com.thanosam.fyluro.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let logger = LauncherAppLogger(
            subsystem: "com.thanosam.fyluro.tests",
            capacity: 200,
            emitOSLog: { _, _, _ in }
        )

        let viewModel = LauncherViewModel(
            sourceDefaulting: StubLauncherSourceDefaulting(path: nil),
            destinationRemembering: StubLauncherDestinationRemembering(initialPath: nil),
            destinationDefaulting: StubLauncherDestinationDefaulting(path: nil),
            pathSchemeSettingsStore: LauncherPathSchemeSettingsStore(
                pathSchemeRemembering: StubLauncherPathSchemeRemembering(initialConfiguration: .default)
            ),
            destinationPathSchemeCache: InMemoryDestinationPathSchemeCache(),
            sourceScanner: LauncherSharedSourceScanner(),
            finderOpening: StubLauncherFinderOpening(),
            userDefaults: defaults,
            devHooksState: .disabled,
            appLogger: logger
        )

        viewModel.sourcePath = sourceURL.path
        viewModel.destinationPath = destinationURL.path

        let readyDeadline = Date().addingTimeInterval(30)
        while !viewModel.canStart && Date() < readyDeadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(viewModel.canStart, "ViewModel did not become ready for ingest")

        viewModel.startIngest()

        let finishDeadline = Date().addingTimeInterval(60)
        while viewModel.isRunning && Date() < finishDeadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertFalse(viewModel.isRunning, "Ingest did not finish in time")
        XCTAssertEqual(viewModel.uiState, .success)

        let entries = logger.snapshotEntries()
        let appMessages = entries.filter { $0.category == .app }.map(\.message)
        let engineMessages = entries.filter { $0.category == .engine }.map(\.message)

        XCTAssertTrue(appMessages.contains("ingest_started"))
        XCTAssertTrue(appMessages.contains("ingest_completed"))
        XCTAssertTrue(engineMessages.contains("command_started"))
        XCTAssertTrue(engineMessages.contains("scan_summary"))
        XCTAssertTrue(engineMessages.contains("copy_stage_completed"))
        XCTAssertTrue(engineMessages.contains("commit_stage_completed"))

        let startedEntry = try XCTUnwrap(entries.first(where: { $0.category == .app && $0.message == "ingest_started" }))
        XCTAssertEqual(startedEntry.metadata["source_path"], sourceURL.path)
        XCTAssertEqual(startedEntry.metadata["destination_path"], destinationURL.path)
    }
}
