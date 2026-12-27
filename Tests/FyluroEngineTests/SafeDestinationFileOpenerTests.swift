import Foundation
import XCTest
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
@testable import FyluroEngine

final class SafeDestinationFileOpenerTests: XCTestCase {
    private var baseRoot: URL!
    private var libraryRoot: URL!
    private var outsideRoot: URL!

    override func setUpWithError() throws {
        let unique = "fyluro-safe-opener-\(UUID().uuidString.lowercased())"
        baseRoot = URL(fileURLWithPath: "/private/tmp/\(unique)", isDirectory: true)
        libraryRoot = baseRoot.appendingPathComponent("library", isDirectory: true)
        outsideRoot = baseRoot.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: libraryRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outsideRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let baseRoot {
            try? FileManager.default.removeItem(at: baseRoot)
        }
    }

    func testContainmentHandlesPrivateTmpPrefixAndRejectsEscape() throws {
        let opener = SafeDestinationFileOpener(destinationRoot: libraryRoot)
        let unique = baseRoot.lastPathComponent
        let tmpTarget = "/tmp/\(unique)/library/2026/202606/cam/Photos/IMG_0001.JPG"

        let components = try opener.relativePathComponents(for: tmpTarget)
        XCTAssertEqual(components.directoryComponents, ["2026", "202606", "cam", "Photos"])
        XCTAssertEqual(components.filename, "IMG_0001.JPG")

        let outsidePath = outsideRoot.appendingPathComponent("escape.jpg").path
        XCTAssertThrowsError(try opener.relativePathComponents(for: outsidePath)) { error in
            guard case SafeDestinationFileOpenerError.outsideDestinationRoot(let message) = error else {
                return XCTFail("Expected outsideDestinationRoot, got \(error)")
            }
            XCTAssertTrue(message.contains("outside library root"))
        }

        let traversalPath = "\(libraryRoot.path)/2026/../../outside/escape.jpg"
        XCTAssertThrowsError(try opener.relativePathComponents(for: traversalPath)) { error in
            guard case SafeDestinationFileOpenerError.outsideDestinationRoot = error else {
                return XCTFail("Expected outsideDestinationRoot, got \(error)")
            }
        }
    }

    func testRejectsIntermediateAndLeafSymlinks() throws {
        let opener = SafeDestinationFileOpener(destinationRoot: libraryRoot)

        let dirLink = libraryRoot.appendingPathComponent("symlink-dir", isDirectory: true)
        try FileManager.default.createSymbolicLink(atPath: dirLink.path, withDestinationPath: outsideRoot.path)
        let pathThroughDirLink = dirLink.appendingPathComponent("IMG_0001.JPG").path

        XCTAssertThrowsError(try opener.inspectExistingEntry(atPath: pathThroughDirLink)) { error in
            guard case SafeDestinationFileOpenerError.symlinkNotAllowed(let message) = error else {
                return XCTFail("Expected symlinkNotAllowed, got \(error)")
            }
            XCTAssertTrue(message.contains("symbolic link"))
        }

        let realFile = outsideRoot.appendingPathComponent("target.jpg")
        try Data("target".utf8).write(to: realFile)
        let leafLink = libraryRoot.appendingPathComponent("leaf.jpg")
        try FileManager.default.createSymbolicLink(atPath: leafLink.path, withDestinationPath: realFile.path)

        XCTAssertThrowsError(try opener.openExistingFileForRead(atPath: leafLink.path, disableOSCache: false)) { error in
            guard case SafeDestinationFileOpenerError.symlinkNotAllowed = error else {
                return XCTFail("Expected symlinkNotAllowed, got \(error)")
            }
        }

        let danglingLink = libraryRoot.appendingPathComponent("dangling.jpg")
        try FileManager.default.createSymbolicLink(
            atPath: danglingLink.path,
            withDestinationPath: outsideRoot.appendingPathComponent("missing.jpg").path
        )
        XCTAssertThrowsError(try opener.inspectExistingEntry(atPath: danglingLink.path)) { error in
            guard case SafeDestinationFileOpenerError.symlinkNotAllowed = error else {
                return XCTFail("Expected symlinkNotAllowed, got \(error)")
            }
        }
    }

    func testDirectoryAndNamedPipeReturnNonRegularWithoutBlocking() throws {
        let opener = SafeDestinationFileOpener(destinationRoot: libraryRoot)
        let dirURL = libraryRoot.appendingPathComponent("subdir", isDirectory: true)
        try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)

        XCTAssertEqual(try opener.inspectExistingEntry(atPath: dirURL.path), .nonRegular)
        if case .nonRegular = try opener.openExistingFileForRead(atPath: dirURL.path, disableOSCache: false) {
            // expected
        } else {
            XCTFail("Expected .nonRegular for directory")
        }

        let fifoPath = libraryRoot.appendingPathComponent("pipe.jpg").path
        XCTAssertEqual(mkfifo(fifoPath, 0o600), 0)
        XCTAssertEqual(try opener.inspectExistingEntry(atPath: fifoPath), .nonRegular)
        if case .nonRegular = try opener.openExistingFileForRead(atPath: fifoPath, disableOSCache: false) {
            // expected
        } else {
            XCTFail("Expected .nonRegular for FIFO without blocking")
        }
    }

    func testDatalessFileFailsFastInInspectAndOpen() throws {
        let fileURL = libraryRoot.appendingPathComponent("cloud.jpg")
        try Data("placeholder".utf8).write(to: fileURL)

        var hooks = SafeDestinationFileOpener.Hooks.system
        hooks.isDataless = { _ in true }
        let opener = SafeDestinationFileOpener(destinationRoot: libraryRoot, hooks: hooks)

        XCTAssertThrowsError(try opener.inspectExistingEntry(atPath: fileURL.path)) { error in
            guard case SafeDestinationFileOpenerError.datalessFileNotAllowed(let message) = error else {
                return XCTFail("Expected datalessFileNotAllowed, got \(error)")
            }
            XCTAssertTrue(message.contains("SF_DATALESS"))
        }

        XCTAssertThrowsError(try opener.openExistingFileForRead(atPath: fileURL.path, disableOSCache: true)) { error in
            guard case SafeDestinationFileOpenerError.datalessFileNotAllowed = error else {
                return XCTFail("Expected datalessFileNotAllowed, got \(error)")
            }
        }
    }

    func testDisableOSCacheHookCalledConditionallyAndErrorPropagates() throws {
        let fileURL = libraryRoot.appendingPathComponent("photo.jpg")
        try Data("bytes".utf8).write(to: fileURL)

        var cacheDisableCalls = 0
        var hooks = SafeDestinationFileOpener.Hooks.system
        hooks.disableOSCache = { _ in
            cacheDisableCalls += 1
            return 0
        }
        let opener = SafeDestinationFileOpener(destinationRoot: libraryRoot, hooks: hooks)

        let skippedResult = try opener.openExistingFileForRead(atPath: fileURL.path, disableOSCache: false)
        if case .regularFile(let opened) = skippedResult {
            close(opened.fileDescriptor)
        } else {
            XCTFail("Expected .regularFile")
        }
        XCTAssertEqual(cacheDisableCalls, 0)

        let enabledResult = try opener.openExistingFileForRead(atPath: fileURL.path, disableOSCache: true)
        if case .regularFile(let opened) = enabledResult {
            close(opened.fileDescriptor)
            XCTAssertEqual(opened.identity.sizeBytes, 5)
        } else {
            XCTFail("Expected .regularFile")
        }
        XCTAssertEqual(cacheDisableCalls, 1)

        var failingHooks = SafeDestinationFileOpener.Hooks.system
        failingHooks.disableOSCache = { _ in
            errno = EIO
            return -1
        }
        let failingOpener = SafeDestinationFileOpener(destinationRoot: libraryRoot, hooks: failingHooks)
        XCTAssertThrowsError(try failingOpener.openExistingFileForRead(atPath: fileURL.path, disableOSCache: true)) { error in
            guard case SafeDestinationFileOpenerError.ioFailed(let message) = error else {
                return XCTFail("Expected ioFailed, got \(error)")
            }
            XCTAssertTrue(message.contains("disable OS cache"))
        }
    }
}
