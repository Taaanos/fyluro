import Foundation
import XCTest
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
@testable import FyluroEngine

final class ReceiptWriterTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        let unique = "fyluro-receipt-tests-\(UUID().uuidString.lowercased())"
        tempRoot = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent(unique, isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
    }

    func testPeriodicDeferredAndFullSyncFlushPolicies() throws {
        let sessionID = "session-flush-policies-\(UUID().uuidString.lowercased())"
        let destinationPath = tempRoot
            .appendingPathComponent("_ingest_receipts", isDirectory: true)
            .appendingPathComponent("\(sessionID).ndjson", isDirectory: false)
            .path

        let appender = try FlakyAppender(path: destinationPath, failOnAppendAttempt: nil, fileManager: .default)
        var currentTime = Date(timeIntervalSince1970: 1_000)

        let writer = try ReceiptWriter(
            destRoot: tempRoot,
            sessionID: sessionID,
            fileManager: .default,
            periodicFlushInterval: 2.0,
            nowProvider: { currentTime },
            appenderFactory: { path, _ in
                XCTAssertEqual(path, destinationPath)
                return appender
            }
        )

        currentTime = Date(timeIntervalSince1970: 1_000.5)
        try writer.append(eventType: .scanSummary, phase: .scan, data: ["n": 1], flushPolicy: .periodic)
        currentTime = Date(timeIntervalSince1970: 1_001.5)
        try writer.append(eventType: .scanSummary, phase: .scan, data: ["n": 2], flushPolicy: .periodic)

        XCTAssertEqual(appender.appendCalls, 2)
        XCTAssertEqual(appender.flushCalls, 0)
        XCTAssertEqual(try readEvents(atPath: destinationPath).count, 2)

        currentTime = Date(timeIntervalSince1970: 1_002.0)
        try writer.append(eventType: .scanSummary, phase: .scan, data: ["n": 3], flushPolicy: .periodic)
        XCTAssertEqual(appender.flushCalls, 1)

        try writer.append(eventType: .verifyCompleted, phase: .verify, data: ["n": 4], flushPolicy: .deferred)
        try writer.append(eventType: .fileCommitted, phase: .commit, data: ["n": 5], flushPolicy: .deferred)
        XCTAssertEqual(appender.flushCalls, 1)

        try writer.flush()
        XCTAssertEqual(appender.flushCalls, 2)

        try writer.flush()
        XCTAssertEqual(appender.flushCalls, 2)

        try writer.append(eventType: .sessionFinished, phase: .finalize, data: ["status": "completed"], flushPolicy: .fullSync)
        XCTAssertEqual(appender.flushCalls, 3)
        XCTAssertEqual(appender.fullSyncFlags, [false, false, true])
    }

    func testFlushFailureOnDestinationReplaysUnflushedLinesToLocalFallback() throws {
        let sessionID = "session-flush-fallback-\(UUID().uuidString.lowercased())"
        let destinationPath = tempRoot
            .appendingPathComponent("_ingest_receipts", isDirectory: true)
            .appendingPathComponent("\(sessionID).ndjson", isDirectory: false)
            .path
        let fallbackPath = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("fyluro", isDirectory: true)
            .appendingPathComponent("_ingest_receipts", isDirectory: true)
            .appendingPathComponent("\(sessionID).ndjson", isDirectory: false)
            .path

        let destinationAppender = try FlakyAppender(
            path: destinationPath,
            failOnAppendAttempt: nil,
            failOnFlushAttempt: 2,
            fileManager: .default
        )
        let fallbackAppender = try FlakyAppender(
            path: fallbackPath,
            failOnAppendAttempt: nil,
            fileManager: .default
        )

        let writer = try ReceiptWriter(
            destRoot: tempRoot,
            sessionID: sessionID,
            fileManager: .default,
            appenderFactory: { path, _ in
                if path == destinationPath {
                    return destinationAppender
                }
                return fallbackAppender
            }
        )

        try writer.append(eventType: .sessionStarted, phase: .scan, data: ["source": "/source"], flushPolicy: .immediate)
        try writer.append(eventType: .verifyCompleted, phase: .verify, data: ["copied_count": 1], flushPolicy: .deferred)
        try writer.append(eventType: .fileCommitted, phase: .commit, data: ["path": "a.jpg"], flushPolicy: .deferred)

        XCTAssertEqual(writer.sink.kind, .destination)

        try writer.flush()

        XCTAssertEqual(writer.sink.kind, .localFallback)
        XCTAssertEqual(writer.sinkTransitions.count, 1)

        let fallbackEvents = try readEvents(atPath: fallbackPath)
        XCTAssertEqual(fallbackEvents.count, 2)
        XCTAssertEqual(fallbackEvents[0]["event_index"] as? Int, 2)
        XCTAssertEqual(fallbackEvents[0]["event_type"] as? String, ReceiptEventType.verifyCompleted.rawValue)
        XCTAssertEqual(fallbackEvents[1]["event_index"] as? Int, 3)
        XCTAssertEqual(fallbackEvents[1]["event_type"] as? String, ReceiptEventType.fileCommitted.rawValue)
    }

    func testRejectsDestinationSymlinkAndExistingReceiptWithoutFallingBack() throws {
        let outsideRoot = tempRoot.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outsideRoot, withIntermediateDirectories: true)
        let fallbackRoot = tempRoot.appendingPathComponent("fallback", isDirectory: true)
        let destRoot = tempRoot.appendingPathComponent("dest", isDirectory: true)
        try FileManager.default.createDirectory(at: destRoot, withIntermediateDirectories: true)

        // _ingest_receipts directory symlink.
        try FileManager.default.createSymbolicLink(
            atPath: destRoot.appendingPathComponent("_ingest_receipts").path,
            withDestinationPath: outsideRoot.path
        )
        XCTAssertThrowsError(try ReceiptWriter(
            destRoot: destRoot,
            sessionID: "sym-dir",
            fallbackRoot: fallbackRoot
        )) { error in
            guard case SafeDestinationFileOpenerError.symlinkNotAllowed = error else {
                return XCTFail("Expected symlinkNotAllowed, got \(error)")
            }
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: outsideRoot.path), [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: fallbackRoot.path))

        // Leaf .ndjson symlink and pre-existing regular file.
        let cleanDest = tempRoot.appendingPathComponent("clean-dest", isDirectory: true)
        let receiptsDir = cleanDest.appendingPathComponent("_ingest_receipts", isDirectory: true)
        try FileManager.default.createDirectory(at: receiptsDir, withIntermediateDirectories: true)

        let outsideFile = outsideRoot.appendingPathComponent("keep.ndjson")
        try Data("keep".utf8).write(to: outsideFile)
        try FileManager.default.createSymbolicLink(
            atPath: receiptsDir.appendingPathComponent("sym-leaf.ndjson").path,
            withDestinationPath: outsideFile.path
        )
        XCTAssertThrowsError(try ReceiptWriter(
            destRoot: cleanDest,
            sessionID: "sym-leaf",
            fallbackRoot: fallbackRoot
        )) { error in
            guard case SafeDestinationFileOpenerError.symlinkNotAllowed = error else {
                return XCTFail("Expected symlinkNotAllowed, got \(error)")
            }
        }
        XCTAssertEqual(try Data(contentsOf: outsideFile), Data("keep".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fallbackRoot.path))

        let existingReceipt = receiptsDir.appendingPathComponent("existing.ndjson")
        try Data("existing".utf8).write(to: existingReceipt)
        XCTAssertThrowsError(try ReceiptWriter(
            destRoot: cleanDest,
            sessionID: "existing",
            fallbackRoot: fallbackRoot
        )) { error in
            XCTAssertEqual(error as? SafeDestinationFileOpenerError, .destinationNowExists)
        }
        XCTAssertEqual(try Data(contentsOf: existingReceipt), Data("existing".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fallbackRoot.path))
    }

    func testRejectsFallbackSymlinkAndAllowsRealTempFallback() throws {
        let outsideRoot = tempRoot.appendingPathComponent("outside-fb", isDirectory: true)
        try FileManager.default.createDirectory(at: outsideRoot, withIntermediateDirectories: true)
        // Regular file as destRoot deterministically makes O_DIRECTORY open fail with ENOTDIR.
        let unusableDest = tempRoot.appendingPathComponent("not-a-dir", isDirectory: false)
        try Data("file".utf8).write(to: unusableDest)

        // Symlink at fallbackRoot/fyluro.
        let badFallback1 = tempRoot.appendingPathComponent("bad-fb-1", isDirectory: true)
        try FileManager.default.createDirectory(at: badFallback1, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            atPath: badFallback1.appendingPathComponent("fyluro").path,
            withDestinationPath: outsideRoot.path
        )
        XCTAssertThrowsError(try ReceiptWriter(
            destRoot: unusableDest,
            sessionID: "fb-sym-1",
            fallbackRoot: badFallback1
        )) { error in
            guard case ReceiptWriterError.noWritableReceiptPath(_, let fallbackError) = error,
                  case SafeDestinationFileOpenerError.symlinkNotAllowed = fallbackError else {
                return XCTFail("Expected noWritableReceiptPath with symlinkNotAllowed, got \(error)")
            }
        }

        // Symlink at fallbackRoot/fyluro/_ingest_receipts.
        let badFallback2 = tempRoot.appendingPathComponent("bad-fb-2", isDirectory: true)
        try FileManager.default.createDirectory(
            at: badFallback2.appendingPathComponent("fyluro", isDirectory: true),
            withIntermediateDirectories: true
        )
        try FileManager.default.createSymbolicLink(
            atPath: badFallback2.appendingPathComponent("fyluro/_ingest_receipts").path,
            withDestinationPath: outsideRoot.path
        )
        XCTAssertThrowsError(try ReceiptWriter(
            destRoot: unusableDest,
            sessionID: "fb-sym-2",
            fallbackRoot: badFallback2
        )) { error in
            guard case ReceiptWriterError.noWritableReceiptPath(_, let fallbackError) = error,
                  case SafeDestinationFileOpenerError.symlinkNotAllowed = fallbackError else {
                return XCTFail("Expected noWritableReceiptPath with symlinkNotAllowed, got \(error)")
            }
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: outsideRoot.path), [])

        // Real NSTemporaryDirectory() fallback opens safely via SafeDestinationFileOpener.
        let sessionID = "real-temp-fallback-\(UUID().uuidString.lowercased())"
        let writer = try ReceiptWriter(destRoot: unusableDest, sessionID: sessionID)
        defer { try? FileManager.default.removeItem(atPath: writer.sink.path) }
        XCTAssertEqual(writer.sink.kind, .localFallback)
        try writer.append(eventType: .sessionStarted, phase: .scan, data: ["ok": true], flushPolicy: .immediate)
        let events = try readEvents(atPath: writer.sink.path)
        XCTAssertEqual(events.count, 1)
    }

    private func readEvents(atPath path: String) throws -> [[String: Any]] {
        let fileData = try Data(contentsOf: URL(fileURLWithPath: path, isDirectory: false))
        let text = String(decoding: fileData, as: UTF8.self)

        let lines = text
            .split(whereSeparator: \.isNewline)
            .map(String.init)

        return try lines.map { line in
            let data = Data(line.utf8)
            let object = try JSONSerialization.jsonObject(with: data)
            guard let payload = object as? [String: Any] else {
                XCTFail("Expected receipt event dictionary")
                return [:]
            }
            return payload
        }
    }
}

private final class FlakyAppender: ReceiptAppending {
    private let inner: AnyReceiptAppender
    private let failOnAppendAttempt: Int?
    private let failOnFlushAttempt: Int?
    private(set) var appendCalls = 0
    private(set) var flushCalls = 0
    private(set) var fullSyncFlags: [Bool] = []

    init(
        path: String,
        failOnAppendAttempt: Int?,
        failOnFlushAttempt: Int? = nil,
        fileManager: FileManager
    ) throws {
        self.inner = try AnyReceiptAppender(path: path, fileManager: fileManager)
        self.failOnAppendAttempt = failOnAppendAttempt
        self.failOnFlushAttempt = failOnFlushAttempt
    }

    func append(_ lineData: Data) throws {
        appendCalls += 1
        if failOnAppendAttempt == appendCalls {
            throw ReceiptWriterError.appendFailed(path: "injected", errnoCode: EIO)
        }
        try inner.append(lineData)
    }

    func flush(fullSync: Bool) throws {
        flushCalls += 1
        fullSyncFlags.append(fullSync)
        if failOnFlushAttempt == flushCalls {
            throw ReceiptWriterError.appendFailed(path: "injected-flush", errnoCode: EIO)
        }
        try inner.flush(fullSync: fullSync)
    }
}

private final class AnyReceiptAppender: ReceiptAppending {
    private let fd: Int32
    private let path: String

    init(path: String, fileManager: FileManager) throws {
        self.path = path
        let fileURL = URL(fileURLWithPath: path, isDirectory: false)
        let dirURL = fileURL.deletingLastPathComponent()
        try fileManager.createDirectory(at: dirURL, withIntermediateDirectories: true)

        if !fileManager.fileExists(atPath: path),
           !fileManager.createFile(atPath: path, contents: nil) {
            throw ReceiptWriterError.openFailed(path: path, errnoCode: errno)
        }

        let descriptor = open(path, O_WRONLY | O_APPEND)
        if descriptor == -1 {
            throw ReceiptWriterError.openFailed(path: path, errnoCode: errno)
        }
        self.fd = descriptor
    }

    deinit {
        _ = close(fd)
    }

    func append(_ lineData: Data) throws {
        try lineData.withUnsafeBytes { rawBuffer in
            guard var pointer = rawBuffer.baseAddress else {
                return
            }

            var remainingBytes = rawBuffer.count
            while remainingBytes > 0 {
                let bytesWritten = write(fd, pointer, remainingBytes)
                if bytesWritten < 0 {
                    if errno == EINTR {
                        continue
                    }
                    throw ReceiptWriterError.appendFailed(path: path, errnoCode: errno)
                }

                remainingBytes -= bytesWritten
                pointer = pointer.advanced(by: bytesWritten)
            }
        }
    }

    func flush(fullSync: Bool) throws {
        #if canImport(Darwin)
        if fullSync {
            if fcntl(fd, F_FULLFSYNC) == 0 {
                return
            }
            if errno != ENOTSUP && errno != EINVAL && errno != ENOTTY {
                throw ReceiptWriterError.appendFailed(path: path, errnoCode: errno)
            }
        }
        #endif
        if fsync(fd) != 0 {
            throw ReceiptWriterError.appendFailed(path: path, errnoCode: errno)
        }
    }
}
