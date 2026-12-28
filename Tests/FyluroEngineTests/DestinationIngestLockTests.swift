import Foundation
import FyluroCore
import XCTest
@testable import FyluroEngine
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

final class DestinationIngestLockTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("fyluro-dest-lock-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
        tempRoot = nil
        try super.tearDownWithError()
    }

    func testDirectoryLockBlocksSamePathAndSymlinkAliasAndReleasesCleanly() throws {
        let destination = tempRoot.appendingPathComponent("dest", isDirectory: true)
        let symlinkAlias = tempRoot.appendingPathComponent("dest-link", isDirectory: true)
        let fallbackDir = tempRoot.appendingPathComponent("locks", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: symlinkAlias, withDestinationURL: destination)

        let manager = SystemDestinationIngestLockManager(fallbackLockDirectory: fallbackDir)
        let canonical = destination.resolvingSymlinksInPath().standardizedFileURL.path

        let first = manager.acquire(destinationURL: destination, canonicalPath: canonical, logger: NoopIngestLogger())
        guard case .acquired(let token) = first else {
            return XCTFail("Expected first lock acquisition to succeed")
        }

        let secondSamePath = manager.acquire(destinationURL: destination, canonicalPath: canonical, logger: NoopIngestLogger())
        guard case .alreadyLocked = secondSamePath else {
            return XCTFail("Expected second acquisition on same path to be blocked")
        }

        let secondSymlink = manager.acquire(destinationURL: symlinkAlias, canonicalPath: canonical, logger: NoopIngestLogger())
        guard case .alreadyLocked = secondSymlink else {
            return XCTFail("Expected second acquisition via symlink alias to be blocked")
        }

        // I-9: primary directory flock writes zero files into the destination or fallback directory.
        let destContents = try FileManager.default.contentsOfDirectory(atPath: destination.path)
        XCTAssertTrue(destContents.isEmpty, "Expected destination to stay untouched, found: \(destContents)")
        XCTAssertFalse(FileManager.default.fileExists(atPath: fallbackDir.path))

        token.release()

        let third = manager.acquire(destinationURL: destination, canonicalPath: canonical, logger: NoopIngestLogger())
        guard case .acquired(let thirdToken) = third else {
            return XCTFail("Expected re-acquisition after release to succeed")
        }
        thirdToken.release()
    }

    func testMissingDestinationFallsBackToLocalTempLock() throws {
        let missingDestination = tempRoot.appendingPathComponent("does-not-exist", isDirectory: true)
        let fallbackDir = tempRoot.appendingPathComponent("locks", isDirectory: true)
        let manager = SystemDestinationIngestLockManager(fallbackLockDirectory: fallbackDir)
        let canonical = missingDestination.standardizedFileURL.path

        let first = manager.acquire(destinationURL: missingDestination, canonicalPath: canonical, logger: NoopIngestLogger())
        guard case .acquired(let token) = first else {
            return XCTFail("Expected fallback lock acquisition to succeed")
        }

        let second = manager.acquire(destinationURL: missingDestination, canonicalPath: canonical, logger: NoopIngestLogger())
        guard case .alreadyLocked = second else {
            return XCTFail("Expected second fallback acquisition to be blocked")
        }

        XCTAssertFalse(FileManager.default.fileExists(atPath: missingDestination.path))
        let lockFiles = try FileManager.default.contentsOfDirectory(atPath: fallbackDir.path)
        XCTAssertEqual(lockFiles.count, 1)
        XCTAssertTrue(lockFiles[0].hasSuffix(".lock"))

        token.release()

        let third = manager.acquire(destinationURL: missingDestination, canonicalPath: canonical, logger: NoopIngestLogger())
        guard case .acquired(let thirdToken) = third else {
            return XCTFail("Expected fallback re-acquisition after release to succeed")
        }
        thirdToken.release()
    }

    func testUnsupportedDirectoryFlockFallsBackToLocalTempLock() throws {
        let destination = tempRoot.appendingPathComponent("dest-enotsup", isDirectory: true)
        let fallbackDir = tempRoot.appendingPathComponent("locks-enotsup", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)

        let sentinelDirFD: Int32 = 9001
        let manager = SystemDestinationIngestLockManager(
            fallbackLockDirectory: fallbackDir,
            openDirectory: { _ in sentinelDirFD },
            flockDescriptor: { fd, operation in
                if fd == sentinelDirFD {
                    errno = ENOTSUP
                    return -1
                }
                return flock(fd, operation)
            },
            closeDescriptor: { fd in
                if fd != sentinelDirFD {
                    _ = close(fd)
                }
            }
        )
        let canonical = destination.resolvingSymlinksInPath().standardizedFileURL.path

        let first = manager.acquire(destinationURL: destination, canonicalPath: canonical, logger: NoopIngestLogger())
        guard case .acquired(let token) = first else {
            return XCTFail("Expected fallback lock acquisition on ENOTSUP to succeed")
        }

        let second = manager.acquire(destinationURL: destination, canonicalPath: canonical, logger: NoopIngestLogger())
        guard case .alreadyLocked = second else {
            return XCTFail("Expected second fallback acquisition on ENOTSUP to be blocked")
        }

        let destContents = try FileManager.default.contentsOfDirectory(atPath: destination.path)
        XCTAssertTrue(destContents.isEmpty)
        let lockFiles = try FileManager.default.contentsOfDirectory(atPath: fallbackDir.path)
        XCTAssertEqual(lockFiles.count, 1)

        token.release()

        let third = manager.acquire(destinationURL: destination, canonicalPath: canonical, logger: NoopIngestLogger())
        guard case .acquired(let thirdToken) = third else {
            return XCTFail("Expected fallback re-acquisition after release to succeed")
        }
        thirdToken.release()
    }

    func testIngestSessionRejectsConcurrentRunWithoutWritingEvidence() throws {
        let source = tempRoot.appendingPathComponent("source", isDirectory: true)
        let destination = tempRoot.appendingPathComponent("destination", isDirectory: true)
        let fallbackDir = tempRoot.appendingPathComponent("locks-session", isDirectory: true)
        try FileManager.default.createDirectory(at: source.appendingPathComponent("DCIM"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let samplePhoto = source.appendingPathComponent("DCIM/IMG_0001.JPG")
        try Data("sample-bytes".utf8).write(to: samplePhoto)

        let lockManager = SystemDestinationIngestLockManager(fallbackLockDirectory: fallbackDir)
        let canonical = destination.resolvingSymlinksInPath().standardizedFileURL.path
        guard case .acquired(let heldToken) = lockManager.acquire(
            destinationURL: destination,
            canonicalPath: canonical,
            logger: NoopIngestLogger()
        ) else {
            return XCTFail("Expected test to acquire destination lock first")
        }
        defer { heldToken.release() }

        for dryRun in [false, true] {
            let request = IngestRequest(
                sourceURL: source,
                destinationURL: destination,
                sourceResolution: "explicit",
                destinationResolution: "explicit",
                pathScheme: .default,
                dryRun: dryRun,
                writePDF: false,
                jsonSummaryRequested: false,
                detectTimeoutSeconds: 1,
                pickSource: false,
                pickDestination: false
            )
            let session = IngestSession(request: request, logger: NoopIngestLogger(), faultInjection: .none)
            session.destinationLockManager = lockManager

            XCTAssertThrowsError(try session.run()) { error in
                guard case .destinationLocked(let lockedPath) = error as? IngestPreflightError else {
                    return XCTFail("Expected IngestPreflightError.destinationLocked (dryRun=\(dryRun)), got \(error)")
                }
                XCTAssertEqual(lockedPath, canonical)
                XCTAssertTrue(error.localizedDescription.contains("already running"))
            }
        }

        // I-9: lock-rejected runs create no receipt or staging folders.
        let destContents = try FileManager.default.contentsOfDirectory(atPath: destination.path)
        XCTAssertTrue(destContents.isEmpty, "Expected no writes on destinationLocked, found: \(destContents)")
    }
}
