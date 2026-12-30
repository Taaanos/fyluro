import Foundation
import FyluroCore
import XCTest
@testable import FyluroEngine

final class StagingSessionCleanupTests: XCTestCase {
    private var baseRoot: URL!
    private var destRoot: URL!
    private var outsideRoot: URL!

    override func setUpWithError() throws {
        let unique = "fyluro-cleanup-tests-\(UUID().uuidString.lowercased())"
        baseRoot = URL(fileURLWithPath: "/private/tmp/\(unique)", isDirectory: true)
        destRoot = baseRoot.appendingPathComponent("dest", isDirectory: true)
        outsideRoot = baseRoot.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: destRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outsideRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let baseRoot {
            try? FileManager.default.removeItem(at: baseRoot)
        }
    }

    func testRemovesNestedSessionDirectoryAndEmptyStagingRoot() throws {
        let sessionDir = destRoot.appendingPathComponent("_ingest_staging/session-1", isDirectory: true)
        let nestedDir = sessionDir.appendingPathComponent("DCIM/100", isDirectory: true)
        try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: true)
        try Data("a".utf8).write(to: nestedDir.appendingPathComponent("IMG_0001.JPG"))
        try Data("b".utf8).write(to: sessionDir.appendingPathComponent(".fyluro-temp.tmp"))

        let removed = try StagingSessionCleanup(destinationRoot: destRoot).removeIfPresent(path: sessionDir.path)
        XCTAssertTrue(removed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: sessionDir.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: destRoot.appendingPathComponent("_ingest_staging").path))
    }

    func testKeepsStagingRootWhenSiblingSessionExists() throws {
        let stagingRoot = destRoot.appendingPathComponent("_ingest_staging", isDirectory: true)
        let session1 = stagingRoot.appendingPathComponent("session-1", isDirectory: true)
        let session2 = stagingRoot.appendingPathComponent("session-2", isDirectory: true)
        try FileManager.default.createDirectory(at: session1, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: session2, withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: session2.appendingPathComponent("IMG_0002.JPG"))

        let removed = try StagingSessionCleanup(destinationRoot: destRoot).removeIfPresent(path: session1.path)
        XCTAssertTrue(removed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: session1.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: session2.appendingPathComponent("IMG_0002.JPG").path))
    }

    func testReturnsFalseWhenStagingRootOrSessionMissing() throws {
        let cleanup = StagingSessionCleanup(destinationRoot: destRoot)
        let missingSession = destRoot.appendingPathComponent("_ingest_staging/missing", isDirectory: true).path
        XCTAssertFalse(try cleanup.removeIfPresent(path: missingSession))

        try FileManager.default.createDirectory(
            at: destRoot.appendingPathComponent("_ingest_staging", isDirectory: true),
            withIntermediateDirectories: true
        )
        XCTAssertFalse(try cleanup.removeIfPresent(path: missingSession))
    }

    func testHandlesTmpVsPrivateTmpPrefix() throws {
        let sessionDir = destRoot.appendingPathComponent("_ingest_staging/session-tmp", isDirectory: true)
        try FileManager.default.createDirectory(at: sessionDir, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: sessionDir.appendingPathComponent("FILE.JPG"))

        let nonPrivatePath = "/tmp/\(baseRoot.lastPathComponent)/dest/_ingest_staging/session-tmp"
        let removed = try StagingSessionCleanup(destinationRoot: destRoot).removeIfPresent(path: nonPrivatePath)
        XCTAssertTrue(removed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: sessionDir.path))
    }

    func testRejectsOutsideDestinationAndNonStagingPaths() throws {
        let cleanup = StagingSessionCleanup(destinationRoot: destRoot)
        let outsideSession = outsideRoot.appendingPathComponent("_ingest_staging/session-1").path
        XCTAssertThrowsError(try cleanup.removeIfPresent(path: outsideSession)) { error in
            guard case SafeDestinationFileOpenerError.outsideDestinationRoot = error else {
                return XCTFail("Expected outsideDestinationRoot, got \(error)")
            }
        }

        let libraryDir = destRoot.appendingPathComponent("2026/202606", isDirectory: true)
        try FileManager.default.createDirectory(at: libraryDir, withIntermediateDirectories: true)
        XCTAssertThrowsError(try cleanup.removeIfPresent(path: libraryDir.path)) { error in
            guard case SafeDestinationFileOpenerError.outsideDestinationRoot = error else {
                return XCTFail("Expected outsideDestinationRoot, got \(error)")
            }
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: libraryDir.path))

        let nestedUnderSession = destRoot.appendingPathComponent("_ingest_staging/session-1/sub", isDirectory: true)
        XCTAssertThrowsError(try cleanup.removeIfPresent(path: nestedUnderSession.path)) { error in
            guard case SafeDestinationFileOpenerError.outsideDestinationRoot = error else {
                return XCTFail("Expected outsideDestinationRoot, got \(error)")
            }
        }
    }

    func testRejectsSymlinksAtStagingRootSessionAndNestedEntries() throws {
        let outsideFile = outsideRoot.appendingPathComponent("secret.txt")
        try Data("secret".utf8).write(to: outsideFile)

        // Symlink at _ingest_staging.
        let stagingRoot = destRoot.appendingPathComponent("_ingest_staging")
        try FileManager.default.createSymbolicLink(atPath: stagingRoot.path, withDestinationPath: outsideRoot.path)
        let cleanup = StagingSessionCleanup(destinationRoot: destRoot)
        XCTAssertThrowsError(try cleanup.removeIfPresent(path: stagingRoot.appendingPathComponent("s1").path)) { error in
            guard case SafeDestinationFileOpenerError.symlinkNotAllowed = error else {
                return XCTFail("Expected symlinkNotAllowed, got \(error)")
            }
        }
        XCTAssertEqual(try Data(contentsOf: outsideFile), Data("secret".utf8))
        try FileManager.default.removeItem(at: stagingRoot)

        // Symlink at <SessionID>.
        try FileManager.default.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
        let sessionLink = stagingRoot.appendingPathComponent("session-link")
        try FileManager.default.createSymbolicLink(atPath: sessionLink.path, withDestinationPath: outsideRoot.path)
        XCTAssertThrowsError(try cleanup.removeIfPresent(path: sessionLink.path)) { error in
            guard case SafeDestinationFileOpenerError.symlinkNotAllowed = error else {
                return XCTFail("Expected symlinkNotAllowed, got \(error)")
            }
        }
        XCTAssertEqual(try Data(contentsOf: outsideFile), Data("secret".utf8))
        try FileManager.default.removeItem(at: sessionLink)

        // Symlink file inside <SessionID>.
        let sessionWithFileLink = stagingRoot.appendingPathComponent("session-file-link", isDirectory: true)
        try FileManager.default.createDirectory(at: sessionWithFileLink, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            atPath: sessionWithFileLink.appendingPathComponent("link.jpg").path,
            withDestinationPath: outsideFile.path
        )
        XCTAssertThrowsError(try cleanup.removeIfPresent(path: sessionWithFileLink.path)) { error in
            guard case SafeDestinationFileOpenerError.symlinkNotAllowed = error else {
                return XCTFail("Expected symlinkNotAllowed, got \(error)")
            }
        }
        XCTAssertEqual(try Data(contentsOf: outsideFile), Data("secret".utf8))

        // Symlink directory inside <SessionID>.
        let sessionWithDirLink = stagingRoot.appendingPathComponent("session-dir-link", isDirectory: true)
        try FileManager.default.createDirectory(at: sessionWithDirLink, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            atPath: sessionWithDirLink.appendingPathComponent("subdir-link").path,
            withDestinationPath: outsideRoot.path
        )
        XCTAssertThrowsError(try cleanup.removeIfPresent(path: sessionWithDirLink.path)) { error in
            guard case SafeDestinationFileOpenerError.symlinkNotAllowed = error else {
                return XCTFail("Expected symlinkNotAllowed, got \(error)")
            }
        }
        XCTAssertEqual(try Data(contentsOf: outsideFile), Data("secret".utf8))
    }

    func testFinalizeEmitsErrorRecordedOnStagingCleanupFailure() throws {
        let sourceDir = baseRoot.appendingPathComponent("src-cleanup-fail", isDirectory: true)
        let destDir = baseRoot.appendingPathComponent("dst-cleanup-fail", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceDir.appendingPathComponent("DCIM"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
        try Data("photo-bytes".utf8).write(to: sourceDir.appendingPathComponent("DCIM/IMG_0001.JPG"))

        let sessionID = "finalize-cleanup-\(UUID().uuidString.lowercased())"
        let request = IngestRequest(
            sessionID: sessionID,
            sourceURL: sourceDir,
            destinationURL: destDir,
            sourceResolution: "explicit",
            destinationResolution: "explicit",
            pathScheme: .default,
            dryRun: false,
            writePDF: false,
            jsonSummaryRequested: false,
            detectTimeoutSeconds: 5,
            pickSource: false,
            pickDestination: false
        )

        final class Collector: @unchecked Sendable {
            private let lock = NSLock()
            var events: [IngestEvent] = []
            func append(_ event: IngestEvent) { lock.lock(); events.append(event); lock.unlock() }
        }
        let collector = Collector()
        let stagingSessionPath = request.stagingSessionPath
        let outsideFile = outsideRoot.appendingPathComponent("keep.txt")
        try Data("keep".utf8).write(to: outsideFile)

        let session = IngestSession(
            request: request,
            logger: NoopIngestLogger(),
            eventObserver: { event in
                collector.append(event)
                if case .phaseChanged(.finalize) = event {
                    // Plant a symlink so StagingSessionCleanup rejects removal safely.
                    let linkPath = URL(fileURLWithPath: stagingSessionPath, isDirectory: true)
                        .appendingPathComponent("guard-link").path
                    try? FileManager.default.createSymbolicLink(atPath: linkPath, withDestinationPath: outsideFile.path)
                }
            }
        )

        let result = try session.run()
        XCTAssertEqual(result.finalStatus, "completed")
        XCTAssertGreaterThanOrEqual(result.counts.errors, 1)
        let finalizeErrors = collector.events.compactMap { event -> (IngestPhase, String, [String])? in
            if case let .errorRecorded(phase, message, paths) = event {
                return (phase, message, paths)
            }
            return nil
        }
        XCTAssertTrue(finalizeErrors.contains { phase, message, paths in
            phase == .finalize
                && message.contains("staging session directory")
                && paths == [stagingSessionPath]
        })
    }

    func testFinalizeEmitsErrorRecordedOnPDFExportFailure() throws {
        let sourceDir = baseRoot.appendingPathComponent("src-pdf-fail", isDirectory: true)
        let destDir = baseRoot.appendingPathComponent("dst-pdf-fail", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceDir.appendingPathComponent("DCIM"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
        try Data("photo-bytes".utf8).write(to: sourceDir.appendingPathComponent("DCIM/IMG_0002.JPG"))

        let sessionID = "finalize-pdf-\(UUID().uuidString.lowercased())"
        let request = IngestRequest(
            sessionID: sessionID,
            sourceURL: sourceDir,
            destinationURL: destDir,
            sourceResolution: "explicit",
            destinationResolution: "explicit",
            pathScheme: .default,
            dryRun: false,
            writePDF: true,
            jsonSummaryRequested: false,
            detectTimeoutSeconds: 5,
            pickSource: false,
            pickDestination: false
        )

        let receiptsDir = destDir.appendingPathComponent("_ingest_receipts", isDirectory: true)
        try FileManager.default.createDirectory(at: receiptsDir, withIntermediateDirectories: true)
        let expectedPDFPath = receiptsDir.appendingPathComponent("\(sessionID).summary.pdf").path
        // Pre-creating the target forces renameFileExclusive to fail without altering source code.
        try Data("existing".utf8).write(to: URL(fileURLWithPath: expectedPDFPath))

        final class Collector: @unchecked Sendable {
            private let lock = NSLock()
            var events: [IngestEvent] = []
            func append(_ event: IngestEvent) { lock.lock(); events.append(event); lock.unlock() }
        }
        let collector = Collector()
        let session = IngestSession(
            request: request,
            logger: NoopIngestLogger(),
            eventObserver: { event in
                collector.append(event)
            }
        )

        let result = try session.run()
        XCTAssertEqual(result.finalStatus, "completed")
        XCTAssertGreaterThanOrEqual(result.counts.errors, 1)
        let finalizeErrors = collector.events.compactMap { event -> (IngestPhase, String, [String])? in
            if case let .errorRecorded(phase, message, paths) = event {
                return (phase, message, paths)
            }
            return nil
        }
        XCTAssertTrue(finalizeErrors.contains { phase, message, paths in
            phase == .finalize
                && message.contains("PDF receipt write failed")
                && paths == [expectedPDFPath]
        })
    }
}
